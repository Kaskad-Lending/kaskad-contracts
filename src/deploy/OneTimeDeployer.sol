// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    IPoolAddressesProvider
} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {
    IAaveOracle
} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";

import {
    IUniswapV2Factory
} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Factory.sol";

// Core contracts
import {KSKD} from "src/KSKD.sol";
import {Basket4626} from "src/utils/Basket4626.sol";

// DAO contracts
import {KaskadStrategy} from "src/dao/KaskadStrategy.sol";
import {KaskadGovernor} from "src/dao/KaskadGovernor.sol";
import {KSKDEmissionVault} from "src/dao/KSKDEmissionVault.sol";
import {EmissionManager} from "src/dao/EmissionManager.sol";
import {KaskadActivityTracker} from "src/dao/KaskadActivityTracker.sol";

// Pool contracts
import {StKSKDVault} from "src/pools/StKSKDVault.sol";
import {GrowthPool} from "src/pools/GrowthPool.sol";

// Vesting
import {CommunityRoundVesting} from "src/vesting/CommunityRoundVesting.sol";
import {TeamVesting} from "src/vesting/TeamVesting.sol";

// Utils
import {SupplyAdjustment} from "src/utils/SupplyAdjustment.sol";
import {KaskadRewardsController} from "src/KaskadRewardsController.sol";

// Revenue
import {DaoRevenueSplitter} from "src/revenue-splitter/DaoRevenueSplitter.sol";

/// @title OneTimeDeployer
/// @notice Single-use deployer contract that sets up entire Kaskad tokenomics in constructor
contract OneTimeDeployer {
    // ============ Packed Deployment Result ============
    // Split into chunks to avoid stack too deep
    struct CoreContracts {
        address teamMultisig;
        address treasury;
        address basket;
        address emissionVault;
        address kskd;
        address stKskdVault;
        address supplyAdjustment;
    }

    struct DaoContracts {
        address communityVesting;
        address teamVesting;
        address strategy;
        address governor;
        address emissionManager;
        address rewardsController;
        address activityTracker;
    }

    struct GrowthContracts {
        address growthPool;
        address daoSplitter;
    }

    // ============ Config ============
    struct DeployConfig {
        IPoolAddressesProvider poolProvider;
        address oracle;
        address teamMultisig; // Admin for all contracts
        address treasury; // DAO treasury wallet
        address ecosystemTreasury;
        address coreFundingWallet;
        uint256 epochStartTimestamp; // Shared epoch start for all contracts
        IUniswapV2Factory uniswapFactory; // address(0) for local without pairs
        address[] protocolAssets;
    }

    // ============ Constants ============
    uint16 constant INITIAL_CASHFLOW_TO_VOTERS_BPS = 5000;
    uint16 constant INITIAL_CORE_FUNDING_BPS = 500;

    // ============ Deployed ============
    CoreContracts public core;
    DaoContracts public dao;
    GrowthContracts public growth;
    address[] public kskdPairs;

    // ============ Events ============
    event DeploymentComplete(
        address indexed teamMultisig,
        address indexed governor,
        address indexed kskd
    );
    event PairCreated(address indexed asset, address indexed pair);

    constructor(DeployConfig memory config) {
        _deployCore(config);
        _deployToken(config);
        _deployDao(config);
        _deployRewards(config);
        _deployGrowth(config);
        _wireContracts(config);
        _finalize(config);

        emit DeploymentComplete(core.teamMultisig, dao.governor, core.kskd);
    }

    function _deployCore(DeployConfig memory config) internal {
        core.teamMultisig = config.teamMultisig;
        core.treasury = config.treasury;

        address[] memory emptyTokens = new address[](0);
        core.basket = address(
            new Basket4626(
                "Kaskad DAO Basket",
                "KSKD-BASKET",
                emptyTokens,
                IAaveOracle(config.oracle),
                core.teamMultisig
            )
        );

        core.emissionVault = address(
            new KSKDEmissionVault(config.epochStartTimestamp)
        );
    }

    function _deployToken(DeployConfig memory config) internal {
        // Predict TeamVesting address (will be created after communityVesting)
        // Current nonce + 5 contracts: KSKD, StKSKDVault, SupplyAdjustment, CommunityVesting, TeamVesting
        address predictedTeamVesting = _computeCreateAddress(address(this), 5);

        core.kskd = address(
            new KSKD(
                "Kaskad",
                "KSKD",
                core.emissionVault,
                core.teamMultisig,
                predictedTeamVesting,
                config.ecosystemTreasury
            )
        );

        core.stKskdVault = address(
            new StKSKDVault(
                KSKD(core.kskd),
                "Staked KSKD",
                "stKSKD",
                config.teamMultisig
            )
        );

        core.supplyAdjustment = address(new SupplyAdjustment());

        dao.communityVesting = address(
            new CommunityRoundVesting(IERC20(core.kskd), core.teamMultisig)
        );

        dao.teamVesting = address(
            new TeamVesting(IERC20(core.kskd), core.teamMultisig)
        );

        require(
            dao.teamVesting == predictedTeamVesting,
            "TeamVesting address mismatch"
        );
    }

    /// @dev Compute CREATE address for this contract at given nonce offset
    function _computeCreateAddress(
        address deployer,
        uint256 nonceOffset
    ) internal view returns (address) {
        // Get current contract's nonce (increments with each new contract creation)
        // In constructor, nonce starts at 1 and increments
        // After _deployCore: nonce = 3 (basket + emissionVault + 1 initial)
        // At start of _deployToken: nonce = 3
        // We need: KSKD(3), StKSKD(4), SupplyAdj(5), CommunityVesting(6), TeamVesting(7)
        // But nonceOffset is relative to start of _deployToken
        uint256 nonce = 3 + nonceOffset - 1; // -1 because CREATE uses nonce before increment

        // RLP encode: if nonce < 0x80, it's encoded directly
        if (nonce <= 0x7f) {
            return
                address(
                    uint160(
                        uint256(
                            keccak256(
                                abi.encodePacked(
                                    bytes1(0xd6),
                                    bytes1(0x94),
                                    deployer,
                                    bytes1(uint8(nonce))
                                )
                            )
                        )
                    )
                );
        } else if (nonce <= 0xff) {
            return
                address(
                    uint160(
                        uint256(
                            keccak256(
                                abi.encodePacked(
                                    bytes1(0xd7),
                                    bytes1(0x94),
                                    deployer,
                                    bytes1(0x81),
                                    bytes1(uint8(nonce))
                                )
                            )
                        )
                    )
                );
        } else {
            return
                address(
                    uint160(
                        uint256(
                            keccak256(
                                abi.encodePacked(
                                    bytes1(0xd8),
                                    bytes1(0x94),
                                    deployer,
                                    bytes1(0x82),
                                    bytes2(uint16(nonce))
                                )
                            )
                        )
                    )
                );
        }
    }

    function _deployDao(DeployConfig memory config) internal {
        dao.strategy = address(
            new KaskadStrategy(
                IERC20(core.basket),
                KSKD(core.kskd),
                config.poolProvider,
                core.teamMultisig,
                config.epochStartTimestamp
            )
        );

        dao.governor = address(
            new KaskadGovernor(
                KaskadStrategy(dao.strategy),
                core.teamMultisig,
                config.epochStartTimestamp
            )
        );
    }

    function _deployRewards(DeployConfig memory config) internal {
        dao.emissionManager = address(
            new EmissionManager(
                core.teamMultisig,
                KSKDEmissionVault(core.emissionVault),
                dao.strategy,
                core.kskd,
                config.epochStartTimestamp
            )
        );

        dao.rewardsController = address(
            new KaskadRewardsController(
                dao.emissionManager,
                config.oracle,
                dao.strategy,
                core.kskd,
                config.epochStartTimestamp,
                config.teamMultisig
            )
        );

        dao.activityTracker = address(
            new KaskadActivityTracker(
                KaskadStrategy(dao.strategy),
                KaskadRewardsController(dao.rewardsController),
                config.epochStartTimestamp
            )
        );
    }

    function _deployGrowth(DeployConfig memory config) internal {
        uint256 communityKskd = (KSKD(core.kskd).TOTAL_SUPPLY() * 2326) / 10000;
        uint256 growthBudget = (communityKskd * 25) / 100;

        growth.growthPool = address(
            new GrowthPool(
                IERC20(core.kskd),
                dao.strategy,
                dao.activityTracker,
                dao.rewardsController,
                dao.communityVesting,
                dao.emissionManager,
                growthBudget,
                config.epochStartTimestamp,
                config.teamMultisig
            )
        );

        growth.daoSplitter = address(
            new DaoRevenueSplitter(
                Basket4626(core.basket),
                core.teamMultisig,
                core.treasury,
                config.coreFundingWallet,
                core.supplyAdjustment,
                INITIAL_CASHFLOW_TO_VOTERS_BPS,
                INITIAL_CORE_FUNDING_BPS
            )
        );
    }

    function _wireContracts(DeployConfig memory config) internal {
        // EmissionVault
        KSKDEmissionVault(core.emissionVault).initialize(
            IERC20(core.kskd),
            dao.emissionManager
        );

        // Strategy
        KaskadStrategy(dao.strategy).initialize(
            KaskadGovernor(dao.governor),
            core.stKskdVault
        );

        // SupplyAdjustment (admin = multisig for governance control)
        SupplyAdjustment(core.supplyAdjustment).initialize(
            KSKD(core.kskd),
            IAaveOracle(config.oracle),
            Basket4626(core.basket),
            core.teamMultisig
        );

        // CommunityVesting
        CommunityRoundVesting(dao.communityVesting).initialize(
            growth.growthPool
        );

        // DaoSplitter
        DaoRevenueSplitter(growth.daoSplitter).initialize(dao.strategy);

        // Governor → EmissionManager (for epoch hooks)
        KaskadGovernor(dao.governor).setEmissionManager(dao.emissionManager);

        // EmissionManager → RewardsController
        EmissionManager(dao.emissionManager).initialize(dao.rewardsController);

        // RewardsController → ActivityTracker
        KaskadRewardsController(dao.rewardsController).initialize(
            dao.activityTracker
        );

        // Grant GROWTH_POOL_ROLE to GrowthPool for notifyGrowthPoolReward
        EmissionManager(dao.emissionManager).grantRole(
            EmissionManager(dao.emissionManager).GROWTH_POOL_ROLE(),
            growth.growthPool
        );
    }

    function _finalize(DeployConfig memory config) internal {
        // Create UniV2 pairs if factory provided
        if (address(config.uniswapFactory) != address(0)) {
            _createPairs(config.uniswapFactory, config.protocolAssets);
        }
    }

    function _createPairs(
        IUniswapV2Factory factory,
        address[] memory assets
    ) internal {
        for (uint256 i = 0; i < assets.length; i++) {
            if (assets[i] == address(0)) continue;

            address existing = factory.getPair(core.kskd, assets[i]);
            if (existing != address(0)) {
                kskdPairs.push(existing);
                emit PairCreated(assets[i], existing);
                continue;
            }

            address pair = factory.createPair(core.kskd, assets[i]);
            kskdPairs.push(pair);
            emit PairCreated(assets[i], pair);
        }
    }

    function getKskdPairs() external view returns (address[] memory) {
        return kskdPairs;
    }
}
