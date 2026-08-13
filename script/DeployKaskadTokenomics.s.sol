// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {ICollector as IAaveCollector} from "@aave-v3-origin/src/contracts/treasury/ICollector.sol";
import {EmissionManagerV2} from "../src/dao/EmissionManagerV2.sol";
import {KSKDEmissionVault} from "../src/dao/KSKDEmissionVault.sol";
import {KaskadRewardsController} from "../src/KaskadRewardsController.sol";
import {SupplyAdjustmentV2} from "../src/utils/SupplyAdjustmentV2.sol";
import {
    EpochFeeDistributor,
    IKaskadGovernorView,
    IActivityTrackerView,
    ICollector as IFeeCollector,
    IRewardsControllerLike
} from "../src/revenue-splitter/EpochFeeDistributor.sol";

interface IEpochConfigDeploymentView {
    function START_TIMESTAMP() external view returns (uint256);
    function DURATION() external view returns (uint256);
}

interface ILegacyRewardsControllerDeploymentView is IEpochConfigDeploymentView {
    function EMISSION_MANAGER() external view returns (address);
    function ORACLE() external view returns (address);
    function strategy() external view returns (address);
    function KSKD_TOKEN() external view returns (address);
    function getAssetsList() external view returns (address[] memory);
}

interface ITrackerDeploymentView is IEpochConfigDeploymentView {
    function REWARDS() external view returns (address);
    function STRATEGY() external view returns (address);
}

interface IVaultDeploymentView is IEpochConfigDeploymentView {
    function emissionManager() external view returns (address);
    function kskd() external view returns (address);
}

interface IStrategyDeploymentView is IEpochConfigDeploymentView {
    function kskd() external view returns (address);
    function governor() external view returns (address);
    function activityTracker() external view returns (address);
    function addressesProvider() external view returns (address);
}

interface IGovernorDeploymentView is IEpochConfigDeploymentView {
    function strategy() external view returns (address);
}

contract DeployKaskadTokenomics is Script {
    bytes32 private constant EXPECTED_FUNDS_ADMIN_ROLE = "FUNDS_ADMIN";

    struct DeployConfig {
        uint256 expectedChainId;
        address admin;
        address pauser;
        address keeper;
        address guardian;
        address pool;
        address collector;
        address kskd;
        address governor;
        address tracker;
        address currentRewardsController;
        address vault;
        address strategy;
        address oracle;
        address operationalTreasury;
        address coreWallet;
        address daoReserve;
        uint256 epochStartTimestamp;
        uint256 epochDuration;
    }

    struct DeployedContracts {
        EmissionManagerV2 emissionManager;
        KaskadRewardsController rewardsController;
        SupplyAdjustmentV2 supplyAdjustment;
        EpochFeeDistributor feeDistributor;
    }

    function run() external returns (DeployedContracts memory deployed) {
        DeployConfig memory config = _loadConfig();
        _validateConfig(config);

        uint256 deployerKey = vm.envUint("DEPLOYER_KEY");
        vm.startBroadcast(deployerKey);
        deployed = _deploy(config);
        vm.stopBroadcast();

        _printDeployment(deployed);
    }

    function _loadConfig() internal view returns (DeployConfig memory config) {
        config.expectedChainId = vm.envUint("EXPECTED_CHAIN_ID");
        config.admin = vm.envAddress("ADMIN");
        config.pauser = vm.envAddress("PAUSER");
        config.keeper = vm.envAddress("KEEPER");
        config.guardian = vm.envAddress("GUARDIAN");
        config.pool = vm.envAddress("POOL");
        config.collector = vm.envAddress("COLLECTOR");
        config.kskd = vm.envAddress("KSKD");
        config.governor = vm.envAddress("GOVERNOR");
        config.tracker = vm.envAddress("TRACKER");
        config.currentRewardsController = vm.envAddress("CURRENT_REWARDS_CONTROLLER");
        config.vault = vm.envAddress("EMISSION_VAULT");
        config.strategy = vm.envAddress("STRATEGY");
        config.oracle = vm.envAddress("ORACLE");
        config.operationalTreasury = vm.envAddress("OPERATIONAL_TREASURY");
        config.coreWallet = vm.envAddress("CORE_WALLET");
        config.daoReserve = vm.envAddress("DAO_RESERVE");
        config.epochStartTimestamp = vm.envUint("EPOCH_START_TIMESTAMP");
        config.epochDuration = vm.envUint("EPOCH_DURATION");
    }

    function _validateConfig(DeployConfig memory config) internal view {
        if (config.expectedChainId == 0 || block.chainid != config.expectedChainId) revert InvalidConfig();
        if (
            config.admin == address(0) || config.pauser == address(0) || config.keeper == address(0)
                || config.guardian == address(0) || config.pool == address(0) || config.collector == address(0)
                || config.kskd == address(0) || config.governor == address(0) || config.tracker == address(0)
                || config.currentRewardsController == address(0) || config.vault == address(0)
                || config.strategy == address(0) || config.oracle == address(0)
                || config.operationalTreasury == address(0) || config.coreWallet == address(0)
                || config.daoReserve == address(0)
        ) revert InvalidConfig();
        if (config.epochDuration < 1 days || config.epochDuration > 365 days) revert InvalidConfig();
        if (config.epochStartTimestamp > block.timestamp && config.epochStartTimestamp - block.timestamp > 24 hours) {
            revert InvalidConfig();
        }

        address[9] memory dependencies = [
            config.pool,
            config.collector,
            config.kskd,
            config.governor,
            config.tracker,
            config.currentRewardsController,
            config.vault,
            config.strategy,
            config.oracle
        ];
        for (uint256 i = 0; i < dependencies.length; ++i) {
            if (dependencies[i].code.length == 0) revert InvalidConfig();
        }

        _validateMarket(config);
        _validateEpoch(config.vault, config);
        _validateEpoch(config.strategy, config);
        _validateEpoch(config.tracker, config);
        _validateEpoch(config.governor, config);
        _validateEpoch(config.currentRewardsController, config);

        ILegacyRewardsControllerDeploymentView legacy =
            ILegacyRewardsControllerDeploymentView(config.currentRewardsController);
        address currentEmissionManager = legacy.EMISSION_MANAGER();
        if (currentEmissionManager.code.length == 0) revert InvalidConfig();
        if (IVaultDeploymentView(config.vault).emissionManager() != currentEmissionManager) {
            revert InvalidConfig();
        }
        if (IVaultDeploymentView(config.vault).kskd() != config.kskd) revert InvalidConfig();
        IStrategyDeploymentView strategy = IStrategyDeploymentView(config.strategy);
        if (
            strategy.kskd() != config.kskd || strategy.governor() != config.governor
                || strategy.activityTracker() != config.tracker
        ) revert InvalidConfig();
        if (ITrackerDeploymentView(config.tracker).REWARDS() != config.currentRewardsController) {
            revert InvalidConfig();
        }
        if (ITrackerDeploymentView(config.tracker).STRATEGY() != config.strategy) revert InvalidConfig();
        if (IGovernorDeploymentView(config.governor).strategy() != config.strategy) revert InvalidConfig();
        if (
            legacy.ORACLE() != config.oracle || legacy.strategy() != config.strategy
                || legacy.KSKD_TOKEN() != config.kskd
        ) revert InvalidConfig();
        if (legacy.getAssetsList().length == 0) revert InvalidConfig();
    }

    function _validateMarket(DeployConfig memory config) private view {
        IPool pool = IPool(config.pool);
        IPoolAddressesProvider provider = pool.ADDRESSES_PROVIDER();
        if (address(provider).code.length == 0) revert InvalidConfig();
        if (provider.getPool() != config.pool || provider.getPriceOracle() != config.oracle) {
            revert InvalidConfig();
        }
        if (IStrategyDeploymentView(config.strategy).addressesProvider() != address(provider)) {
            revert InvalidConfig();
        }
        if (pool.getReservesList().length == 0) revert InvalidConfig();
        if (IAaveCollector(config.collector).FUNDS_ADMIN_ROLE() != EXPECTED_FUNDS_ADMIN_ROLE) {
            revert InvalidConfig();
        }
        if (IAccessControl(config.collector).getRoleAdmin(EXPECTED_FUNDS_ADMIN_ROLE) != bytes32(0)) {
            revert InvalidConfig();
        }
        if (!IAccessControl(config.collector).hasRole(bytes32(0), config.admin)) revert InvalidConfig();
    }

    function _validateEpoch(address target, DeployConfig memory config) private view {
        IEpochConfigDeploymentView epochConfig = IEpochConfigDeploymentView(target);
        if (
            epochConfig.START_TIMESTAMP() != config.epochStartTimestamp
                || epochConfig.DURATION() != config.epochDuration
        ) revert InvalidConfig();
    }

    function _deploy(DeployConfig memory config) internal returns (DeployedContracts memory deployed) {
        KaskadEmissionDeployment emissionDeployment = new KaskadEmissionDeployment(config);
        deployed.emissionManager = emissionDeployment.emissionManager();
        deployed.rewardsController = emissionDeployment.rewardsController();
        deployed.supplyAdjustment = new SupplyAdjustmentV2(config.kskd, config.keeper, config.guardian);
        deployed.feeDistributor = new EpochFeeDistributor(
            EpochFeeDistributor.Config({
                pool: IPool(config.pool),
                collector: IFeeCollector(config.collector),
                kskd: config.kskd,
                governor: IKaskadGovernorView(config.governor),
                tracker: IActivityTrackerView(config.tracker),
                rewardsController: IRewardsControllerLike(config.currentRewardsController),
                operationalTreasury: config.operationalTreasury,
                supplyAdjustment: address(deployed.supplyAdjustment),
                coreWallet: config.coreWallet,
                daoReserve: config.daoReserve,
                owner: config.admin
            })
        );
    }

    function _printDeployment(DeployedContracts memory deployed) internal pure {
        console.log("EmissionManagerV2:", address(deployed.emissionManager));
        console.log("RewardsController:", address(deployed.rewardsController));
        console.log("SupplyAdjustmentV2:", address(deployed.supplyAdjustment));
        console.log("EpochFeeDistributor:", address(deployed.feeDistributor));
    }

    error InvalidConfig();
}

contract KaskadEmissionDeployment {
    EmissionManagerV2 public immutable emissionManager;
    KaskadRewardsController public immutable rewardsController;

    constructor(DeployKaskadTokenomics.DeployConfig memory config) {
        emissionManager = new EmissionManagerV2(
            config.admin,
            KSKDEmissionVault(config.vault),
            config.strategy,
            config.kskd,
            config.oracle,
            config.epochStartTimestamp,
            config.epochDuration
        );
        rewardsController = new KaskadRewardsController(
            address(emissionManager),
            config.oracle,
            config.strategy,
            config.kskd,
            config.epochStartTimestamp,
            config.epochDuration,
            config.admin,
            config.pauser
        );
        if (rewardsController.PREVIOUS_CONTROLLER() != config.currentRewardsController) {
            revert DeployKaskadTokenomics.InvalidConfig();
        }
        emissionManager.initialize(address(rewardsController));
    }
}
