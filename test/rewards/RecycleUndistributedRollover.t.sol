// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {KSKD} from "../../src/KSKD.sol";
import {MockAaveOracle} from "../BaseTest.t.sol";

contract SyncStrategyRR {
    uint16 public undistributedToNextEpochBps = 10_000;
    uint16 public emissionSplitBps = 10_000;
}

contract SyncScaledAsset {
    mapping(address => uint256) internal balances;
    uint256 internal totalSupply_;

    function decimals() external pure returns (uint8) {
        return 18;
    }

    function setBalance(address user, uint256 balance, uint256 total) external {
        balances[user] = balance;
        totalSupply_ = total;
    }

    function scaledBalanceOf(address user) external view returns (uint256) {
        return balances[user];
    }

    function scaledTotalSupply() external view returns (uint256) {
        return totalSupply_;
    }
}

contract RecycleUndistributedRolloverTest is Test {
    uint256 internal constant DURATION = 30 days;

    KSKDEmissionVault internal vault;
    KSKD internal kskd;
    SyncStrategyRR internal strategy;
    MockAaveOracle internal oracle;
    EmissionManager internal manager;
    KaskadRewardsController internal controller;
    SyncScaledAsset internal asset;

    address internal callbackAsset;
    address internal callbackUser;
    uint256 internal callbackTotalSupply;
    uint256 internal callbackUserBalance;

    function setUp() public {
        uint256 epochStart = block.timestamp;

        vault = new KSKDEmissionVault(epochStart, DURATION);
        kskd = new KSKD("Kaskad", "KSKD", address(vault), address(this), address(this), address(this));
        strategy = new SyncStrategyRR();
        oracle = new MockAaveOracle();
        manager = new EmissionManager(address(this), vault, address(strategy), address(kskd), epochStart, DURATION);
        controller = new KaskadRewardsController(
            address(manager), address(oracle), address(strategy), address(kskd), epochStart, DURATION, address(this)
        );
        asset = new SyncScaledAsset();

        controller.initialize(address(this));
        manager.initialize(address(controller));
        vault.initialize(kskd, address(manager));
        manager.grantRole(manager.DISTRIBUTOR_ROLE(), address(controller));

        asset.setBalance(address(this), 100 ether, 100 ether);
        address[] memory supplierAssets = new address[](1);
        supplierAssets[0] = address(asset);
        address[] memory borrowerAssets = new address[](0);
        manager.configureAssets(supplierAssets, borrowerAssets);
    }

    function test_recordUndistributedUsesCurrentEpochBucket() public {
        vm.warp(block.timestamp + 3 * DURATION);
        controller.recordUndistributed(address(kskd), 100 ether);
        assertEq(controller.getUndistributed(3, address(kskd)), 100 ether);
    }

    function test_syncEpochsRoutesOldBucketToCurrentEpoch() public {
        controller.recordUndistributed(address(kskd), 1_000 ether);

        vm.warp(block.timestamp + 5 * DURATION);
        controller.syncEpochs();

        assertEq(controller.nextEpochToProcess(), 5);
        assertEq(controller.getUndistributed(0, address(kskd)), 0);
        assertEq(controller.getRecycledForEpoch(5, address(kskd)), 1_000 ether);
        assertEq(manager.appliedRolloverForEpoch(5), 1_000 ether);
    }

    function test_syncEpochsAggregatesMultipleMissedBucketsIntoCurrentEpoch() public {
        controller.recordUndistributed(address(kskd), 300 ether);

        vm.warp(block.timestamp + DURATION);
        controller.recordUndistributed(address(kskd), 500 ether);

        vm.warp(block.timestamp + 4 * DURATION);
        controller.syncEpochs();

        assertEq(controller.getRecycledForEpoch(5, address(kskd)), 800 ether);
        assertEq(manager.appliedRolloverForEpoch(5), 800 ether);
    }

    function test_handleActionAutoSyncsBeforeTrackerCallback() public {
        controller.recordUndistributed(address(kskd), 250 ether);

        vm.warp(block.timestamp + 2 * DURATION);

        vm.prank(address(asset));
        controller.handleAction(address(0xBEEF), 11 ether, 7 ether);

        assertEq(controller.nextEpochToProcess(), 2);
        assertEq(manager.appliedRolloverForEpoch(2), 250 ether);
        assertEq(callbackAsset, address(asset));
        assertEq(callbackUser, address(0xBEEF));
        assertEq(callbackTotalSupply, 11 ether);
        assertEq(callbackUserBalance, 7 ether);
    }

    function closeUserEpochs(address[] calldata, address) external {}

    function handleAction(address asset_, address user, uint256 totalSupply, uint256 userBalance) external {
        callbackAsset = asset_;
        callbackUser = user;
        callbackTotalSupply = totalSupply;
        callbackUserBalance = userBalance;
    }
}
