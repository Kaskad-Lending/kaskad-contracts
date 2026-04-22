// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";

import {IUniswapV2Factory} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Factory.sol";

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
        uint256 epochDuration;
        IUniswapV2Factory uniswapFactory; // address(0) for local without pairs
        address[] protocolAssets;
    }

    // ============ Deployed ============
    CoreContracts public core;
    DaoContracts public dao;
    GrowthContracts public growth;
    address[] public kskdPairs;

    // ============ Events ============
    event DeploymentComplete(address indexed teamMultisig, address indexed governor, address indexed kskd);
    event PairCreated(address indexed asset, address indexed pair);

    constructor(DeployConfig memory config) {
        if (config.epochDuration == 0) config.epochDuration = 30 days;
        _deployCore(config);
        _deployToken(config);
        _deployDao(config);
        _deployRewards(config);
        _deployGrowth(config);
        _wireContracts(config);
        if (address(config.uniswapFactory) != address(0)) _createPairs(config.uniswapFactory, config.protocolAssets);

        emit DeploymentComplete(core.teamMultisig, dao.governor, core.kskd);
    }

    function _deployCore(DeployConfig memory config) internal {
        core.teamMultisig = config.teamMultisig;
        core.treasury = config.treasury;
        core.basket = address(
            new Basket4626(
                "Kaskad DAO Basket", "KSKD-BASKET", new address[](0), IAaveOracle(config.oracle), core.teamMultisig
            )
        );

        core.emissionVault = address(new KSKDEmissionVault(config.epochStartTimestamp, config.epochDuration));
    }

    function _deployToken(DeployConfig memory config) internal {
        // Predict TeamVesting address (will be created after communityVesting)
        // Current nonce + 5 contracts: KSKD, StKSKDVault, SupplyAdjustment, CommunityVesting, TeamVesting
        address predictedTeamVesting = _computeCreateAddress(address(this), 5);

        core.kskd = address(
            new KSKD(
                "Kaskad", "KSKD", core.emissionVault, core.teamMultisig, predictedTeamVesting, config.ecosystemTreasury
            )
        );

        core.stKskdVault = address(new StKSKDVault(KSKD(core.kskd), "Staked KSKD", "stKSKD", config.teamMultisig));

        core.supplyAdjustment = address(new SupplyAdjustment());

        dao.communityVesting = address(new CommunityRoundVesting(IERC20(core.kskd), core.teamMultisig));

        dao.teamVesting = address(new TeamVesting(IERC20(core.kskd), core.teamMultisig));

        require(dao.teamVesting == predictedTeamVesting, "TeamVesting address mismatch");
    }

    /// @dev Compute CREATE address for this contract at given nonce offset
    function _computeCreateAddress(address deployer, uint256 nonceOffset) internal pure returns (address) {
        // Get current contract's nonce (increments with each new contract creation)
        // In constructor, nonce starts at 1 and increments
        // After _deployCore: nonce = 3 (basket + emissionVault + 1 initial)
        // At start of _deployToken: nonce = 3
        // We need: KSKD(3), StKSKD(4), SupplyAdj(5), CommunityVesting(6), TeamVesting(7)
        // But nonceOffset is relative to start of _deployToken
        uint256 nonce = 3 + nonceOffset - 1; // -1 because CREATE uses nonce before increment

        // RLP encode: if nonce < 0x80, it's encoded directly
        if (nonce <= 0x7f) {
            return address(
                uint160(
                    uint256(keccak256(abi.encodePacked(bytes1(0xd6), bytes1(0x94), deployer, bytes1(uint8(nonce)))))
                )
            );
        } else if (nonce <= 0xff) {
            return address(
                uint160(
                    uint256(
                        keccak256(
                            abi.encodePacked(bytes1(0xd7), bytes1(0x94), deployer, bytes1(0x81), bytes1(uint8(nonce)))
                        )
                    )
                )
            );
        } else {
            return address(
                uint160(
                    uint256(
                        keccak256(
                            abi.encodePacked(bytes1(0xd8), bytes1(0x94), deployer, bytes1(0x82), bytes2(uint16(nonce)))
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
                config.epochStartTimestamp,
                config.epochDuration
            )
        );

        dao.governor = address(
            new KaskadGovernor(
                KaskadStrategy(dao.strategy), core.teamMultisig, config.epochStartTimestamp, config.epochDuration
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
                config.epochStartTimestamp,
                config.epochDuration
            )
        );

        dao.rewardsController = address(
            new KaskadRewardsController(
                dao.emissionManager,
                config.oracle,
                dao.strategy,
                core.kskd,
                config.epochStartTimestamp,
                config.epochDuration,
                config.teamMultisig
            )
        );

        dao.activityTracker = address(
            new KaskadActivityTracker(
                KaskadStrategy(dao.strategy),
                KaskadRewardsController(dao.rewardsController),
                config.epochStartTimestamp,
                config.epochDuration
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
                growthBudget,
                config.epochStartTimestamp,
                config.epochDuration
            )
        );

        growth.daoSplitter = address(
            new DaoRevenueSplitter(
                Basket4626(core.basket),
                core.teamMultisig,
                core.treasury,
                config.coreFundingWallet,
                core.supplyAdjustment
            )
        );
    }

    function _wireContracts(DeployConfig memory config) internal {
        KaskadStrategy strategy = KaskadStrategy(dao.strategy);
        KaskadGovernor governor = KaskadGovernor(dao.governor);
        EmissionManager emissionManager = EmissionManager(dao.emissionManager);
        KaskadRewardsController rewardsController = KaskadRewardsController(dao.rewardsController);

        KSKDEmissionVault(core.emissionVault).initialize(IERC20(core.kskd), dao.emissionManager);
        strategy.initialize(governor, core.stKskdVault);
        strategy.setActivityTracker(dao.activityTracker);
        SupplyAdjustment(core.supplyAdjustment)
            .initialize(KSKD(core.kskd), IAaveOracle(config.oracle), Basket4626(core.basket), core.teamMultisig);
        CommunityRoundVesting(dao.communityVesting).initialize(growth.growthPool);
        DaoRevenueSplitter(growth.daoSplitter).initialize(dao.strategy);
        governor.setEmissionManager(dao.emissionManager);
        emissionManager.initialize(dao.rewardsController);
        rewardsController.initialize(dao.activityTracker);
        emissionManager.grantRole(emissionManager.DISTRIBUTOR_ROLE(), dao.governor);
        emissionManager.grantRole(emissionManager.DISTRIBUTOR_ROLE(), dao.rewardsController);
        emissionManager.grantRole(emissionManager.GROWTH_POOL_ROLE(), growth.growthPool);
    }

    function _createPairs(IUniswapV2Factory factory, address[] memory assets) internal {
        for (uint256 i = 0; i < assets.length; ++i) {
            address asset = assets[i];
            if (asset == address(0)) continue;
            address pair = factory.getPair(core.kskd, asset);
            if (pair == address(0)) pair = factory.createPair(core.kskd, asset);
            kskdPairs.push(pair);
            emit PairCreated(asset, pair);
        }
    }

    function getKskdPairs() external view returns (address[] memory) {
        return kskdPairs;
    }
}
