// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {Environment} from "../../script/utils/Environment.sol";

import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";

/// @title TestEnvironment
/// @notice Base test contract that provides access to Environment configs and deployed contracts
abstract contract TestEnvironment is Test, Environment {
    // Deployed addresses (loaded from reports or set in setUp)
    address public poolProxy;
    address public poolAddressesProvider;
    address public poolConfigurator;
    address public aaveOracle;
    address public treasury;

    // Tokenomics addresses
    address public kskd;
    address public governor;
    address public strategy;
    address public stKskdVault;
    address public rewardsController;
    address public activityTracker;
    address public emissionVault;
    address public emissionManager;
    address public teamMultisig;
    address public supplyAdjustment;
    address public growthPool;
    address public communityVesting;
    address public daoSplitter;

    /// @notice Load Aave deployment from reports
    function _loadAave() internal {
        AaveDeployment memory d = loadAaveDeployment();
        poolProxy = d.poolProxy;
        poolAddressesProvider = d.poolAddressesProvider;
        poolConfigurator = d.poolConfigurator;
        aaveOracle = d.aaveOracle;
        treasury = d.treasury;
    }

    /// @notice Load Tokenomics deployment from reports
    function _loadTokenomics() internal {
        TokenomicsDeployment memory d = loadTokenomicsDeployment();
        kskd = d.kskd;
        governor = d.governor;
        strategy = d.strategy;
        stKskdVault = d.stKskdVault;
        rewardsController = d.rewardsController;
        activityTracker = d.activityTracker;
        emissionVault = d.emissionVault;
        emissionManager = d.emissionManager;
        teamMultisig = d.teamMultisig;
        supplyAdjustment = d.supplyAdjustment;
        growthPool = d.growthPool;
        communityVesting = d.communityVesting;
        daoSplitter = d.daoSplitter;
    }

    /// @notice Load all deployments
    function _loadAll() internal {
        _loadAave();
        _loadTokenomics();
    }

    /// @notice Get pool interface
    function pool() internal view returns (IPool) {
        return IPool(poolProxy);
    }

    /// @notice Get oracle interface  
    function oracle() internal view returns (IAaveOracle) {
        return IAaveOracle(aaveOracle);
    }

    /// @notice Get addresses provider interface
    function addressesProvider() internal view returns (IPoolAddressesProvider) {
        return IPoolAddressesProvider(poolAddressesProvider);
    }
}

