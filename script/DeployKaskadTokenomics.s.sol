// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    IAaveOracle
} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {
    IPoolAddressesProvider
} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {
    DataTypes
} from "@aave-v3-origin/src/contracts/protocol/libraries/types/DataTypes.sol";
import {
    IAaveIncentivesController
} from "@aave-v3-origin/src/contracts/interfaces/IAaveIncentivesController.sol";
import {
    IncentivizedERC20
} from "@aave-v3-origin/src/contracts/protocol/tokenization/base/IncentivizedERC20.sol";

// Core contracts
import {KSKD} from "../src/KSKD.sol";
import {Basket4626} from "../src/utils/Basket4626.sol";

// DAO contracts
import {KaskadStrategy} from "../src/dao/KaskadStrategy.sol";
import {KaskadGovernor} from "../src/dao/KaskadGovernor.sol";
import {KSKDEmissionVault} from "../src/dao/KSKDEmissionVault.sol";
import {EmissionManager} from "../src/dao/EmissionManager.sol";
import {KaskadActivityTracker} from "../src/dao/KaskadActivityTracker.sol";

// Pool contracts
import {StKSKDVault} from "../src/pools/StKSKDVault.sol";
import {GrowthPool} from "../src/pools/GrowthPool.sol";

// Vesting
import {CommunityRoundVesting} from "../src/vesting/CommunityRoundVesting.sol";
import {TeamVesting} from "../src/vesting/TeamVesting.sol";

// Utils
import {SupplyAdjustment} from "../src/utils/SupplyAdjustment.sol";
import {KaskadRewardsController} from "../src/KaskadRewardsController.sol";

// Revenue
import {
    DaoRevenueSplitter
} from "../src/revenue-splitter/DaoRevenueSplitter.sol";
import {KaskadTokenomicsReporter} from "./utils/KaskadTokenomicsReporter.sol";

/**
 * @title DeployKaskadTokenomics
 * @notice Deploys all Kaskad tokenomics contracts
 *
 * Deployment Order:
 *
 * Phase 1 - Base Infrastructure:
 *   1. Basket4626
 *   3. KSKDEmissionVault (uninitialized - no KSKD yet)
 *
 * Phase 2 - KSKD Token:
 *   4. KSKD (mints 39% to EmissionVault)
 *   5. StKSKDVault
 *   6. SupplyAdjustment
 *   7. CommunityRoundVesting (for community round investors)
 *
 * Phase 3 - DAO & Governance:
 *   8. KaskadStrategy
 *   9. KaskadGovernor
 *
 * Phase 4 - Rewards:
 *   10. EmissionManager
 *   11. KaskadRewardsController
 *   12. KaskadActivityTracker
 *
 * Phase 5 - Growth:
 *   13. GrowthPool
 *   14. DaoRevenueSplitter
 *
 * Phase 6 - Configuration:
 *   - Wire all contracts together
 */
contract DeployKaskadTokenomics is Script {
    // ============ Config ============
    uint16 constant INITIAL_CASHFLOW_TO_VOTERS_BPS = 5000;
    uint16 constant INITIAL_CORE_FUNDING_BPS = 500;

    // ============ Config ============
    struct DeployConfig {
        address deployer;
        address poolProvider;
        address oracle;
        address teamMultisig;
        address treasury;
        address teamVesting;
        address ecosystemTreasury;
        address coreFundingWallet;
        uint256 epochStartTimestamp;
        bool verbose;
        bool simulateGov;
    }

    // ============ Deployed Contracts ============
    struct Contracts {
        address teamMultisig;
        address treasury;
        Basket4626 basket;
        KSKDEmissionVault emissionVault;
        KSKD kskd;
        StKSKDVault stKskdVault;
        SupplyAdjustment supplyAdjustment;
        CommunityRoundVesting communityVesting;
        TeamVesting teamVesting;
        KaskadStrategy strategy;
        KaskadGovernor governor;
        EmissionManager emissionManager;
        KaskadRewardsController rewardsController;
        KaskadActivityTracker activityTracker;
        GrowthPool growthPool;
        DaoRevenueSplitter daoSplitter;
    }

    function run() external returns (Contracts memory c) {
        DeployConfig memory cfg = _loadConfig();

        console.log(
            "[Kaskad] DeployKaskadTokenomics starting (chainId=%s)",
            block.chainid
        );

        uint256 deployerKey = vm.envUint("DEPLOYER_KEY");
        vm.startBroadcast(deployerKey);

        _deployPhase1(c, cfg);
        _deployPhase2(c, cfg);
        _deployPhase3(c, cfg);
        _deployPhase4(c, cfg);
        _deployPhase5(c, cfg);

        c.supplyAdjustment.initialize(
            c.kskd,
            IAaveOracle(cfg.oracle),
            c.basket,
            c.teamMultisig
        );

        vm.stopBroadcast();

        if (cfg.simulateGov) {
            _wireWithGovernance(c, cfg.verbose);
        }

        uint256 growthBudget = (c.kskd.TOTAL_SUPPLY() * 2326 * 25) /
            (10000 * 100);
        string memory reportPath = _writeReport(c, growthBudget);
        console.log("[report] %s", reportPath);

        return c;
    }

    function _loadConfig() internal returns (DeployConfig memory cfg) {
        uint256 deployerKey = vm.envUint("DEPLOYER_KEY");
        cfg.deployer = vm.addr(deployerKey);
        cfg.verbose = vm.envOr("VERBOSE", false);
        cfg.simulateGov = vm.envOr("SIMULATE_GOV_ACTIONS", true);

        string memory marketReport = vm.readFile(
            "reports/local-market-deployment.json"
        );
        cfg.poolProvider = vm.parseJsonAddress(
            marketReport,
            ".poolAddressesProvider"
        );
        cfg.oracle = vm.parseJsonAddress(marketReport, ".aaveOracle");

        cfg.teamMultisig = vm.envOr("TEAM_MULTISIG", cfg.deployer);
        cfg.treasury = vm.envOr("TREASURY", cfg.deployer);
        cfg.teamVesting = vm.envOr("TEAM_VESTING", cfg.deployer);
        cfg.ecosystemTreasury = vm.envOr("ECOSYSTEM_TREASURY", cfg.deployer);
        cfg.coreFundingWallet = vm.envOr("CORE_FUNDING_WALLET", cfg.deployer);
        // Epoch start timestamp: all contracts share this value for synchronized epochs
        // Can be set via EPOCH_START_TIMESTAMP env var, otherwise uses current block.timestamp
        cfg.epochStartTimestamp = vm.envOr(
            "EPOCH_START_TIMESTAMP",
            block.timestamp
        );
    }

    function _deployPhase1(
        Contracts memory c,
        DeployConfig memory cfg
    ) internal {
        console.log("[phase] Base infrastructure");
        c.teamMultisig = cfg.teamMultisig;
        c.treasury = cfg.treasury;
        address[] memory basketTokens = new address[](0);
        c.basket = new Basket4626(
            "Kaskad DAO Basket",
            "KSKD-BASKET",
            basketTokens,
            IAaveOracle(cfg.oracle),
            c.teamMultisig
        );
        c.emissionVault = new KSKDEmissionVault(cfg.epochStartTimestamp);
    }

    function _deployPhase2(
        Contracts memory c,
        DeployConfig memory cfg
    ) internal {
        console.log("[phase] KSKD token");

        // Predict TeamVesting address before creating KSKD
        // TeamVesting will be created right after supplyAdjustment (nonce + 3)
        uint64 currentNonce = vm.getNonce(cfg.deployer);
        address predictedTeamVesting = vm.computeCreateAddress(
            cfg.deployer,
            currentNonce + 4
        );

        c.kskd = _createKSKD(c, cfg, predictedTeamVesting);
        c.stKskdVault = new StKSKDVault(
            c.kskd,
            "Staked KSKD",
            "stKSKD",
            c.teamMultisig
        );
        c.supplyAdjustment = new SupplyAdjustment();
        c.communityVesting = new CommunityRoundVesting(c.kskd, c.teamMultisig);
        c.teamVesting = new TeamVesting(
            IERC20(address(c.kskd)),
            c.teamMultisig
        );

        // Verify prediction was correct
        require(
            address(c.teamVesting) == predictedTeamVesting,
            "TeamVesting address mismatch"
        );
    }

    /// @notice Override in LocalDeploy to use MockKSKD
    function _createKSKD(
        Contracts memory c,
        DeployConfig memory,
        address teamVestingAddr
    ) internal virtual returns (KSKD) {
        return
            new KSKD(
                "Kaskad",
                "KSKD",
                address(c.emissionVault),
                c.teamMultisig,
                teamVestingAddr,
                c.treasury
            );
    }

    function _deployPhase3(
        Contracts memory c,
        DeployConfig memory cfg
    ) internal {
        console.log("[phase] DAO and governance");
        c.strategy = new KaskadStrategy(
            IERC20(address(c.basket)),
            c.kskd,
            IPoolAddressesProvider(cfg.poolProvider),
            c.teamMultisig,
            cfg.epochStartTimestamp
        );
        c.governor = new KaskadGovernor(
            c.strategy,
            c.teamMultisig,
            cfg.epochStartTimestamp
        );
    }

    function _deployPhase4(
        Contracts memory c,
        DeployConfig memory cfg
    ) internal {
        console.log("[phase] Rewards");
        c.emissionManager = new EmissionManager(
            c.teamMultisig,
            c.emissionVault,
            address(c.strategy),
            address(c.kskd),
            cfg.epochStartTimestamp
        );
        c.rewardsController = new KaskadRewardsController(
            address(c.emissionManager),
            cfg.oracle,
            address(c.strategy),
            address(c.kskd),
            cfg.epochStartTimestamp,
            cfg.teamMultisig
        );
        c.activityTracker = new KaskadActivityTracker(
            c.strategy,
            c.rewardsController,
            cfg.epochStartTimestamp
        );
        c.emissionManager.initialize(address(c.rewardsController));
    }

    function _deployPhase5(
        Contracts memory c,
        DeployConfig memory cfg
    ) internal {
        console.log("[phase] Growth");
        uint256 communityKskd = (c.kskd.TOTAL_SUPPLY() * 2326) / 10000;
        uint256 growthBudget = (communityKskd * 25) / 100;
        c.growthPool = new GrowthPool(
            IERC20(address(c.kskd)),
            address(c.strategy),
            address(c.activityTracker),
            address(c.rewardsController),
            address(c.communityVesting),
            address(c.emissionManager),
            growthBudget,
            cfg.epochStartTimestamp,
            cfg.teamMultisig
        );
        c.daoSplitter = new DaoRevenueSplitter(
            c.basket,
            c.teamMultisig,
            c.treasury,
            cfg.coreFundingWallet,
            address(c.supplyAdjustment),
            INITIAL_CASHFLOW_TO_VOTERS_BPS,
            INITIAL_CORE_FUNDING_BPS
        );
    }

    function _wireWithGovernance(Contracts memory c, bool verbose) internal {
        console.log("[phase] Governance wiring (local only)");

        uint256 deployerKey = vm.envUint("DEPLOYER_KEY");
        vm.startBroadcast(deployerKey);

        // EmissionVault initialization
        c.emissionVault.initialize(
            IERC20(address(c.kskd)),
            address(c.emissionManager)
        );

        // Strategy initialization
        c.strategy.initialize(c.governor, address(c.stKskdVault));
        c.strategy.setActivityTracker(address(c.activityTracker));

        // CommunityVesting initialization
        c.communityVesting.initialize(address(c.growthPool));

        // DaoSplitter initialization
        c.daoSplitter.initialize(address(c.strategy));

        // Governor → EmissionManager (for epoch hooks)
        c.governor.setEmissionManager(address(c.emissionManager));

        // RewardsController initialization
        c.rewardsController.initialize(address(c.activityTracker));

        // FIX C-18: Grant DISTRIBUTOR_ROLE to authorized callers of maybeDistributeEpoch
        c.emissionManager.grantRole(
            c.emissionManager.DISTRIBUTOR_ROLE(),
            address(c.governor)
        );
        c.emissionManager.grantRole(
            c.emissionManager.DISTRIBUTOR_ROLE(),
            address(c.rewardsController)
        );

        // FIX Issue #23: Grant GROWTH_POOL_ROLE to GrowthPool for notifyGrowthPoolReward
        c.emissionManager.grantRole(
            c.emissionManager.GROWTH_POOL_ROLE(),
            address(c.growthPool)
        );

        vm.stopBroadcast();

        if (verbose) {
            console.log("Governance wiring complete");
        }
    }

    /// @notice Connect KaskadRewardsController to Aave aTokens
    function _connectToAave(
        address poolProvider,
        address rewardsController,
        address[] memory tokens
    ) internal {
        console.log("[phase] Connecting rewards to Aave aTokens");

        IPoolAddressesProvider provider = IPoolAddressesProvider(poolProvider);
        IPool pool = IPool(provider.getPool());

        uint256 deployerKey = vm.envUint("DEPLOYER_KEY");
        vm.startBroadcast(deployerKey);

        for (uint256 i = 0; i < tokens.length; i++) {
            DataTypes.ReserveDataLegacy memory data = pool.getReserveData(
                tokens[i]
            );
            address aToken = data.aTokenAddress;
            address varDebt = data.variableDebtTokenAddress;

            if (aToken != address(0)) {
                IncentivizedERC20(aToken).setIncentivesController(
                    IAaveIncentivesController(rewardsController)
                );
                console.log("  aToken connected:", aToken);
            }

            if (varDebt != address(0)) {
                IncentivizedERC20(varDebt).setIncentivesController(
                    IAaveIncentivesController(rewardsController)
                );
                console.log("  varDebt connected:", varDebt);
            }
        }

        vm.stopBroadcast();
        console.log("Aave incentives connected");
    }

    function _writeReport(
        Contracts memory c,
        uint256 growthBudget
    ) internal returns (string memory) {
        KaskadTokenomicsReporter reporter = new KaskadTokenomicsReporter();
        KaskadTokenomicsReporter.TokenomicsContracts memory tc;
        tc.teamMultisig = c.teamMultisig;
        tc.treasury = c.treasury;
        tc.basket = address(c.basket);
        tc.emissionVault = address(c.emissionVault);
        tc.kskd = address(c.kskd);
        tc.stKskdVault = address(c.stKskdVault);
        tc.supplyAdjustment = address(c.supplyAdjustment);
        tc.communityVesting = address(c.communityVesting);
        tc.strategy = address(c.strategy);
        tc.governor = address(c.governor);
        tc.emissionManager = address(c.emissionManager);
        tc.rewardsController = address(c.rewardsController);
        tc.activityTracker = address(c.activityTracker);
        tc.growthPool = address(c.growthPool);
        tc.daoSplitter = address(c.daoSplitter);

        KaskadTokenomicsReporter.TokenomicsParams memory params;
        params.emissionSplitBps = c.emissionManager.emissionSplitBps();
        params.cashflowToVotersBps = c.daoSplitter.cashflowToVotersBps();
        params.coreFundingBps = c.daoSplitter.coreFundingBps();
        params.growthBudget = growthBudget;

        return reporter.writeJsonReportTokenomics(tc, params);
    }

    function _printSummary(
        Contracts memory c,
        uint256 growthBudget
    ) internal view {
        console.log("Core:");
        console.log("  TeamMultisig:", c.teamMultisig);
        console.log("  Treasury:", c.treasury);
        console.log("  KSKD:", address(c.kskd));
        console.log("  Basket:", address(c.basket));
        console.log("DAO:");
        console.log("  Strategy:", address(c.strategy));
        console.log("  Governor:", address(c.governor));
        console.log("Emissions:");
        console.log("  EmissionVault:", address(c.emissionVault));
        console.log("  EmissionManager:", address(c.emissionManager));
        console.log("  RewardsController:", address(c.rewardsController));
        console.log("  ActivityTracker:", address(c.activityTracker));
        console.log("Staking & Growth:");
        console.log("  StKSKDVault:", address(c.stKskdVault));
        console.log("  GrowthPool:", address(c.growthPool));
        console.log("  CommunityVesting:", address(c.communityVesting));
        console.log("Revenue:");
        console.log("  DaoSplitter:", address(c.daoSplitter));
        console.log("  SupplyAdjustment:", address(c.supplyAdjustment));
        console.log("Manual steps:");
        console.log("  Transfer KSKD to GrowthPool:", growthBudget / 1e18);
        console.log("  Configure vesting schedules");
        console.log("  Configure reward assets on RewardsController");
        console.log("  Add revenue tokens to Basket4626");
    }
}
