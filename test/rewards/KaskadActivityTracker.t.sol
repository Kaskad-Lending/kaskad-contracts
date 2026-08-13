// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {IKaskadActivityTracker} from "../../src/interfaces/IKaskadActivityTracker.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {EpochConfig} from "../../src/config/kaskad/EpochConfig.sol";

contract KaskadActivityTrackerTest is Test {
    MockStrategyEligibility internal strategy;
    MockRewardsForTracker internal rewards;
    KaskadActivityTracker internal tracker;
    ERC20Mintable internal rewardToken;
    MockScaledBalanceToken internal asset;
    address internal user = address(0xB1);
    address internal userB = address(0xB2);

    uint256 constant EPOCH_DURATION = 30 days;

    function setUp() public {
        strategy = new MockStrategyEligibility();
        rewards = new MockRewardsForTracker();
        tracker = new KaskadActivityTracker(
            strategy, KaskadRewardsController(address(rewards)), block.timestamp, EPOCH_DURATION, address(this)
        );
        rewardToken = new ERC20Mintable("R", "R", 18);
        asset = new MockScaledBalanceToken();

        rewards.setAsset(address(asset), address(rewardToken), 18);
        vm.prank(address(rewards));
        tracker.registerRewardActivation(address(asset), address(rewardToken), 0, 0);
        asset.setBalance(user, 100 ether);
        asset.setTotalSupply(1000 ether);
    }

    function testAccrualWhenEligible() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + 25 days);

        vm.warp(block.timestamp + 10 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        uint256 snapshotIndex = tracker.epochIndexSnapshot(address(asset), address(rewardToken), 0);
        assertGt(snapshotIndex, 0, "Epoch 0 should have snapshot");
    }

    function testCloseUserEpochsWhenEligible() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + 31 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + 31 days);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        uint256 accrued = rewards.accrued(user, address(asset), address(rewardToken));
        assertGt(accrued, 0, "User should have accrued rewards");
    }

    function testCloseUserEpochsKeepsHealthyEligibilityActive() public {
        uint64 eligibleSince = uint64(block.timestamp);
        strategy.setSupplierEligibleSince(user, eligibleSince);
        strategy.setUptimeThresholds(0, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        tracker.closeUserEpochs(assets, user);

        (,,, uint64 supplierSince,,, bool supplierEligible,) = strategy.userEpochState(user);
        assertEq(supplierSince, eligibleSince, "Healthy supplier eligibility must remain active");
        assertTrue(supplierEligible, "Healthy supplier must remain eligible");

        uint256 accruedAfterFirstClose = rewards.accrued(user, address(asset), address(rewardToken));
        assertGt(accruedAfterFirstClose, 0, "Healthy supplier must accrue rewards");
        assertEq(
            rewards.undistributed(1, address(rewardToken)), 0, "Healthy supplier rewards must not be undistributed"
        );

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        tracker.closeUserEpochs(assets, user);

        uint256 accruedAfterSecondClose = rewards.accrued(user, address(asset), address(rewardToken));
        assertGt(accruedAfterSecondClose, accruedAfterFirstClose, "Healthy supplier must keep accruing");
        assertEq(rewards.undistributed(2, address(rewardToken)), 0, "Healthy supplier must not leak rewards");
    }

    function testCloseUserEpochsSyncsAndResetsLostEligibility() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(0, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        strategy.setSupplierEligible(user, false);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        (,,, uint64 supplierSince,,, bool supplierEligible,) = strategy.userEpochState(user);
        assertEq(supplierSince, 0, "closeUserEpochs should reset stale supplier eligibility");
        assertFalse(supplierEligible, "supplier should remain ineligible after reset");

        uint256 accruedAfterReset = rewards.accrued(user, address(asset), address(rewardToken));
        assertGt(accruedAfterReset, 0, "Previously earned rewards should remain accrued");

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        tracker.closeUserEpochs(assets, user);

        uint256 accruedAfterNextClose = rewards.accrued(user, address(asset), address(rewardToken));
        assertEq(accruedAfterNextClose, accruedAfterReset, "Lost eligibility must not accrue future epochs");
        assertGt(rewards.undistributed(2, address(rewardToken)), 0, "Future rewards should become undistributed");
    }

    function testCloseUserEpochsSyncsAndResetsLostBorrowerEligibility() public {
        strategy.setBorrowerEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 0);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        strategy.setBorrowerEligible(user, false);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        (,,,, uint64 borrowerSince,,, bool borrowerEligible) = strategy.userEpochState(user);
        assertEq(borrowerSince, 0, "closeUserEpochs should reset stale borrower eligibility");
        assertFalse(borrowerEligible, "borrower should remain ineligible after reset");

        uint256 accruedAfterReset = rewards.accrued(user, address(asset), address(rewardToken));
        assertGt(accruedAfterReset, 0, "Previously earned borrower rewards should remain accrued");

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        tracker.closeUserEpochs(assets, user);

        uint256 accruedAfterNextClose = rewards.accrued(user, address(asset), address(rewardToken));
        assertEq(accruedAfterNextClose, accruedAfterReset, "Lost borrower eligibility must not accrue future epochs");
        assertGt(
            rewards.undistributed(2, address(rewardToken)), 0, "Future borrower rewards should become undistributed"
        );
    }

    function testHandleActionAndCloseUserEpochsFinalizeLostEligibilityTheSameWay() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setSupplierEligibleSince(userB, uint64(block.timestamp));
        strategy.setUptimeThresholds(0, 5500);

        asset.setBalance(user, 100 ether);
        asset.setBalance(userB, 100 ether);
        asset.setTotalSupply(200 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 200 ether, 100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), userB, 200 ether, 100 ether);

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        strategy.setSupplierEligible(user, false);
        strategy.setSupplierEligible(userB, false);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), userB, 200 ether, 100 ether);

        (,,, uint64 closePathSupplierSince,,,,) = strategy.userEpochState(user);
        (,,, uint64 actionPathSupplierSince,,,,) = strategy.userEpochState(userB);
        assertEq(closePathSupplierSince, 0, "close path must reset stale eligibility");
        assertEq(actionPathSupplierSince, 0, "action path must reset stale eligibility");

        uint256 closePathAccrued = rewards.accrued(user, address(asset), address(rewardToken));
        uint256 actionPathAccrued = rewards.accrued(userB, address(asset), address(rewardToken));
        assertEq(closePathAccrued, actionPathAccrued, "close and action paths must settle the same amount");

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        tracker.closeUserEpochs(assets, user);
        tracker.closeUserEpochs(assets, userB);

        assertEq(
            rewards.accrued(user, address(asset), address(rewardToken)),
            closePathAccrued,
            "close path must not accrue after reset"
        );
        assertEq(
            rewards.accrued(userB, address(asset), address(rewardToken)),
            actionPathAccrued,
            "action path must not accrue after reset"
        );
        assertGt(
            rewards.undistributed(2, address(rewardToken)), 0, "Both paths must route future rewards to undistributed"
        );
    }

    function testUndistributedWhenIneligible() public {
        strategy.setSupplierEligibleSince(user, 0);
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 50 ether);

        vm.warp(block.timestamp + 31 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 50 ether);

        vm.warp(block.timestamp + 31 days);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        uint256 accrued_ = rewards.accrued(user, address(asset), address(rewardToken));
        assertEq(accrued_, 0, "Ineligible user should not have accrued rewards");

        uint256 undist = rewards.undistributed(2, address(rewardToken));
        assertGt(undist, 0, "Should have undistributed rewards for epoch 1");
    }

    function testLazyCalculationAcrossMultipleEpochs() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + 5 * EPOCH_DURATION + 1 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + EPOCH_DURATION + 1 days);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        uint256 accrued_ = rewards.accrued(user, address(asset), address(rewardToken));
        assertGt(accrued_, 0, "User should have accrued rewards across epochs");
    }

    function testFinalizationWhenUserExitsEligibility() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + 25 days);

        strategy.setSupplierEligibleSince(user, 0);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 0);
    }

    function testEpochIndexSnapshotsCreated() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        uint256 epoch0Snapshot = tracker.epochIndexSnapshot(address(asset), address(rewardToken), 0);
        assertEq(epoch0Snapshot, 0, "Epoch 0 snapshot shouldn't exist in epoch 0");

        vm.warp(block.timestamp + 31 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        epoch0Snapshot = tracker.epochIndexSnapshot(address(asset), address(rewardToken), 0);
        assertGt(epoch0Snapshot, 0, "Epoch 0 snapshot should exist after crossing to epoch 1");
    }

    function testUptimeThresholdCheck() public {
        vm.warp(block.timestamp + 15 days);

        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + 20 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(block.timestamp + 31 days);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        uint256 accrued_ = rewards.accrued(user, address(asset), address(rewardToken));

        assertGt(accrued_, 0, "Epoch 1 should have accrued (high uptime)");
    }

    function testHistoricalCallbackValuesDriveTwabExactly() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setSupplierEligibleSince(userB, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        asset.setBalance(user, 100 ether);
        asset.setBalance(userB, 100 ether);
        asset.setTotalSupply(200 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 200 ether, 100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), userB, 200 ether, 100 ether);

        vm.warp(block.timestamp + 15 days);

        uint256 oldSupply = asset.scaledTotalSupply();
        uint256 oldUserBBalance = asset.scaledBalanceOf(userB);

        asset.setBalance(userB, 0);
        asset.setTotalSupply(100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), userB, oldSupply, oldUserBBalance);

        vm.warp(block.timestamp + 16 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 100 ether, 100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), userB, 100 ether, 0);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);
        tracker.closeUserEpochs(assets, userB);

        uint256 accruedUser = rewards.accrued(user, address(asset), address(rewardToken));
        uint256 accruedUserB = rewards.accrued(userB, address(asset), address(rewardToken));

        assertEq(accruedUser, 100 ether, "user must receive the exact full-epoch TWAB reward");
        assertEq(accruedUserB, 50 ether, "userB must receive the exact half-epoch TWAB reward");
        assertEq(
            accruedUser + accruedUserB, 150 ether, "historical callback values must conserve the exact epoch TWAB sum"
        );
    }

    function testMilestoneSourceDataExposesTwabAndRewardState() public {
        uint256 startTs = block.timestamp;
        strategy.setSupplierEligibleSince(user, uint64(startTs));
        strategy.setUptimeThresholds(0, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        vm.warp(startTs + 15 days);
        uint256 oldSupply = asset.scaledTotalSupply();
        uint256 oldUserBalance = asset.scaledBalanceOf(user);
        asset.setBalance(user, 200 ether);
        asset.setTotalSupply(2_000 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, oldSupply, oldUserBalance);

        vm.warp(startTs + EPOCH_DURATION);

        assertEq(tracker.getUserTwabForEpoch(user, address(asset), 0), 150 ether);
        assertEq(tracker.getTotalSupplyTwabForEpoch(address(asset), 0), 1_500 ether);

        (uint64 lastClaimedEpoch, uint128 userIndex, bool initialized) =
            tracker._userRewards(user, address(asset), address(rewardToken));
        assertEq(lastClaimedEpoch, 0);
        assertEq(userIndex, 0);
        assertTrue(initialized);

        assertEq(tracker.lastTvlValue(), strategy.getProtocolTVL());
        assertEq(tracker.lastTvlUpdateTime(), startTs + 15 days);
    }

    function testPassiveHolderClaimsRewardAddedAfterPositionWithoutNewAction() public {
        uint256 startTs = block.timestamp;
        MockStrategyEligibility localStrategy = new MockStrategyEligibility();
        MockRewardsForTracker localRewards = new MockRewardsForTracker();
        KaskadActivityTracker localTracker = new KaskadActivityTracker(
            localStrategy, KaskadRewardsController(address(localRewards)), startTs, EPOCH_DURATION, address(this)
        );
        ERC20Mintable localReward = new ERC20Mintable("LR", "LR", 18);
        MockScaledBalanceToken localAsset = new MockScaledBalanceToken();

        localAsset.setBalance(user, 100 ether);
        localAsset.setTotalSupply(100 ether);
        localStrategy.setSupplierEligibleSince(user, uint64(startTs));
        localStrategy.setUptimeThresholds(0, 0);

        vm.prank(address(localRewards));
        localTracker.handleAction(address(localAsset), user, 100 ether, 100 ether);

        (,, bool initializedBeforeActivation) =
            localTracker._userRewards(user, address(localAsset), address(localReward));
        assertFalse(initializedBeforeActivation);

        vm.warp(startTs + 1 days);
        localRewards.setAsset(address(localAsset), address(localReward), 18);
        vm.prank(address(localRewards));
        localTracker.registerRewardActivation(address(localAsset), address(localReward), 1, 0);

        vm.warp(startTs + 2 * EPOCH_DURATION + 1);
        address[] memory assets = new address[](1);
        assets[0] = address(localAsset);
        localTracker.closeUserEpochs(assets, user);

        assertEq(localRewards.accrued(user, address(localAsset), address(localReward)), 100 ether);
        assertEq(localRewards.undistributed(2, address(localReward)), 0);

        (uint64 lastClaimedEpoch, uint128 userIndex, bool initializedAfterClaim) =
            localTracker._userRewards(user, address(localAsset), address(localReward));
        assertTrue(initializedAfterClaim);
        assertEq(lastClaimedEpoch, 2);
        assertEq(uint256(userIndex), localRewards.getRewardIndex(address(localAsset), address(localReward)));
    }

    function testClaimBeforeRewardActivationDoesNotInitializeOrPay() public {
        uint256 startTs = block.timestamp;
        MockStrategyEligibility localStrategy = new MockStrategyEligibility();
        MockRewardsForTracker localRewards = new MockRewardsForTracker();
        KaskadActivityTracker localTracker = new KaskadActivityTracker(
            localStrategy, KaskadRewardsController(address(localRewards)), startTs, EPOCH_DURATION, address(this)
        );
        ERC20Mintable localReward = new ERC20Mintable("LR", "LR", 18);
        MockScaledBalanceToken localAsset = new MockScaledBalanceToken();

        localAsset.setBalance(user, 100 ether);
        localAsset.setTotalSupply(100 ether);
        localStrategy.setSupplierEligibleSince(user, uint64(startTs));
        localStrategy.setUptimeThresholds(0, 0);
        localRewards.setAsset(address(localAsset), address(localReward), 18);

        vm.prank(address(localRewards));
        localTracker.registerRewardActivation(address(localAsset), address(localReward), 1, 0);

        vm.warp(startTs + 1 days);
        address[] memory assets = new address[](1);
        assets[0] = address(localAsset);
        localTracker.closeUserEpochs(assets, user);

        (,, bool initialized) = localTracker._userRewards(user, address(localAsset), address(localReward));
        assertFalse(initialized);
        assertEq(localRewards.accrued(user, address(localAsset), address(localReward)), 0);
        assertEq(localTracker.lastSnapshotEpoch(address(localAsset), address(localReward)), 1);
    }

    function testNewUserAfterActivationDoesNotReceiveHistoricalReward() public {
        uint256 startTs = block.timestamp;
        MockStrategyEligibility localStrategy = new MockStrategyEligibility();
        MockRewardsForTracker localRewards = new MockRewardsForTracker();
        KaskadActivityTracker localTracker = new KaskadActivityTracker(
            localStrategy, KaskadRewardsController(address(localRewards)), startTs, EPOCH_DURATION, address(this)
        );
        ERC20Mintable localReward = new ERC20Mintable("LR", "LR", 18);
        MockScaledBalanceToken localAsset = new MockScaledBalanceToken();

        vm.warp(startTs + 1 days);
        localRewards.setAsset(address(localAsset), address(localReward), 18);
        vm.prank(address(localRewards));
        localTracker.registerRewardActivation(address(localAsset), address(localReward), 1, 0);

        vm.warp(startTs + 2 * EPOCH_DURATION + 1);
        localAsset.setBalance(user, 100 ether);
        localAsset.setTotalSupply(100 ether);
        localStrategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        localStrategy.setUptimeThresholds(0, 0);

        address[] memory assets = new address[](1);
        assets[0] = address(localAsset);
        localTracker.closeUserEpochs(assets, user);

        assertEq(localRewards.accrued(user, address(localAsset), address(localReward)), 0);
        assertEq(localRewards.undistributed(2, address(localReward)), 0);
    }

    function testEligibilityFinalizationUsesEligibleEpochStartIndex() public {
        uint256 startTs = block.timestamp;
        ERC20Mintable rewardTokenB = new ERC20Mintable("RB", "RB", 18);
        MockScaledBalanceToken assetB = new MockScaledBalanceToken();

        rewards.setAsset(address(assetB), address(rewardTokenB), 18);
        vm.prank(address(rewards));
        tracker.registerRewardActivation(address(assetB), address(rewardTokenB), 0, 0);

        asset.setBalance(user, 100 ether);
        asset.setTotalSupply(100 ether);
        assetB.setBalance(user, 100 ether);
        assetB.setTotalSupply(100 ether);
        strategy.setBorrowerEligibleSince(user, uint64(startTs + 2 * EPOCH_DURATION));
        strategy.setUptimeThresholds(8000, 0);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 100 ether, 100 ether);
        vm.prank(address(rewards));
        tracker.handleAction(address(assetB), user, 100 ether, 100 ether);

        vm.warp(startTs + 4 * EPOCH_DURATION + 1);
        strategy.setBorrowerEligible(user, false);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 100 ether, 100 ether);

        assertEq(rewards.accrued(user, address(assetB), address(rewardTokenB)), 200 ether);
        assertEq(rewards.undistributed(4, address(rewardTokenB)), 0);
    }
}

contract MockStrategyEligibility is IKaskadStrategy {
    mapping(address => uint64) public supplierEligibleSinceMap;
    mapping(address => uint64) public borrowerEligibleSinceMap;
    mapping(address => bool) public supplierEligibleOverrideSet;
    mapping(address => bool) public supplierEligibleOverride;
    mapping(address => bool) public borrowerEligibleOverrideSet;
    mapping(address => bool) public borrowerEligibleOverride;
    uint16 public supplierUptimeThresholdBps = 8000;
    uint16 public borrowerUptimeThresholdBps = 5500;
    uint256 public supplierDepositMinUsd = 100e8;
    uint256 public cachedTVL;

    function setSupplierEligibleSince(address user, uint64 ts) external {
        supplierEligibleSinceMap[user] = ts;
    }

    function setBorrowerEligibleSince(address user, uint64 ts) external {
        borrowerEligibleSinceMap[user] = ts;
    }

    function setSupplierEligible(address user, bool eligible) external {
        supplierEligibleOverrideSet[user] = true;
        supplierEligibleOverride[user] = eligible;
    }

    function setBorrowerEligible(address user, bool eligible) external {
        borrowerEligibleOverrideSet[user] = true;
        borrowerEligibleOverride[user] = eligible;
    }

    function setUptimeThresholds(uint16 supplier, uint16 borrower) external {
        supplierUptimeThresholdBps = supplier;
        borrowerUptimeThresholdBps = borrower;
    }

    function syncParticipation(address) external override {}

    function userEpochState(address user)
        external
        view
        override
        returns (uint256, uint256, uint256, uint64, uint64, uint64, bool, bool)
    {
        uint64 s = supplierEligibleSinceMap[user];
        uint64 b = borrowerEligibleSinceMap[user];
        bool supplierEligible = s != 0;
        if (supplierEligibleOverrideSet[user]) {
            supplierEligible = supplierEligibleOverride[user];
        }
        bool borrowerEligible = b != 0;
        if (borrowerEligibleOverrideSet[user]) {
            borrowerEligible = borrowerEligibleOverride[user];
        }
        return (0, 0, 0, s, b, 0, supplierEligible, borrowerEligible);
    }

    function isEligibleSupplier(address user, uint256) external view override returns (bool) {
        return _supplierEligible(user);
    }

    function isEligibleBorrower(address user, uint256) external view override returns (bool) {
        return _borrowerEligible(user);
    }

    function votingWeight(address) external pure override returns (uint256) {
        return 0;
    }

    function notifyVote(address) external override {}

    function emissionSplitBps() external pure override returns (uint16) {
        return 0;
    }

    function cashflowToVotersBpsGov() external pure override returns (uint16) {
        return 0;
    }

    function supplyAdjustmentShareBpsGov() external pure override returns (uint16) {
        return 0;
    }

    function coreFundingShareBpsGov() external pure override returns (uint16) {
        return 0;
    }

    function milestoneTvlVsVestedBps() external pure override returns (uint16) {
        return 0;
    }

    function undistributedToNextEpochBps() external pure override returns (uint16) {
        return 0;
    }

    function getProtocolTVL() external pure override returns (uint256) {
        return 0;
    }

    function applyDecision(DecisionParams.Decision, uint16) external override {}

    function syncForVoting(address) external override {}

    function resetSupplierEligibility(address user) external override {
        supplierEligibleSinceMap[user] = 0;
        delete supplierEligibleOverrideSet[user];
        delete supplierEligibleOverride[user];
    }

    function resetBorrowerEligibility(address user) external override {
        borrowerEligibleSinceMap[user] = 0;
        delete borrowerEligibleOverrideSet[user];
        delete borrowerEligibleOverride[user];
    }

    function setActivityTracker(address) external override {}

    function _supplierEligible(address user) internal view returns (bool) {
        if (supplierEligibleOverrideSet[user]) {
            return supplierEligibleOverride[user];
        }
        return supplierEligibleSinceMap[user] != 0;
    }

    function _borrowerEligible(address user) internal view returns (bool) {
        if (borrowerEligibleOverrideSet[user]) {
            return borrowerEligibleOverride[user];
        }
        return borrowerEligibleSinceMap[user] != 0;
    }
}

contract MockRewardsForTracker {
    struct Accrued {
        uint256 value;
    }

    mapping(address => mapping(address => mapping(address => Accrued))) public data;
    mapping(uint256 => mapping(address => uint256)) public undistributedPerEpoch;
    mapping(address => address) public rewardByAsset;
    mapping(address => uint8) public decByAsset;
    mapping(address => uint256) public indexByAsset;
    address[] public assetsList;
    uint256 internal immutable startTs = block.timestamp;

    function setAsset(address asset_, address reward, uint8 dec) external {
        if (rewardByAsset[asset_] == address(0)) {
            assetsList.push(asset_);
        }
        rewardByAsset[asset_] = reward;
        decByAsset[asset_] = dec;
    }

    function getAssetAvailableRewardsCount(address asset_) external view returns (uint256) {
        return rewardByAsset[asset_] == address(0) ? 0 : 1;
    }

    function getAssetReward(address asset_, uint256) external view returns (address) {
        return rewardByAsset[asset_];
    }

    function getAssetDecimals(address asset_) external view returns (uint8) {
        return decByAsset[asset_];
    }

    function getAssetsList() external view returns (address[] memory) {
        return assetsList;
    }

    function getRewardIndex(address asset_, address) external view returns (uint256) {
        return indexByAsset[asset_];
    }

    function getCurrentRewardIndex(address asset_, address) external view returns (uint256) {
        return indexByAsset[asset_];
    }

    function updateRewardIndexForTracker(address asset_, address, uint256, uint256) external returns (uint256) {
        indexByAsset[asset_] += 1e18;
        return indexByAsset[asset_];
    }

    function recordAccruedReward(address user, address asset_, address reward, uint256 amount) external {
        data[user][asset_][reward].value += amount;
    }

    function recordUndistributed(address reward, uint256 amount) external {
        uint256 epoch = (block.timestamp - startTs) / 30 days;
        undistributedPerEpoch[epoch][reward] += amount;
    }

    function accrued(address user, address asset_, address reward) external view returns (uint256) {
        return data[user][asset_][reward].value;
    }

    function undistributed(uint256 epoch, address reward) external view returns (uint256) {
        return undistributedPerEpoch[epoch][reward];
    }
}

contract MockScaledBalanceToken {
    mapping(address => uint256) public balances;
    uint256 public totalSupply_;

    function setBalance(address user, uint256 balance) external {
        balances[user] = balance;
    }

    function setTotalSupply(uint256 supply) external {
        totalSupply_ = supply;
    }

    function scaledBalanceOf(address user) external view returns (uint256) {
        return balances[user];
    }

    function scaledTotalSupply() external view returns (uint256) {
        return totalSupply_;
    }
}
