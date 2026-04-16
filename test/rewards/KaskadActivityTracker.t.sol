// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {
    IKaskadActivityTracker
} from "../../src/interfaces/IKaskadActivityTracker.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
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
            strategy,
            KaskadRewardsController(address(rewards)),
            block.timestamp
        );
        rewardToken = new ERC20Mintable("R", "R", 18);
        asset = new MockScaledBalanceToken();

        rewards.setAsset(address(asset), address(rewardToken), 18);
        asset.setBalance(user, 100 ether);
        asset.setTotalSupply(1000 ether);
    }

    function testAccrualWhenEligible() public {
        // User becomes eligible at start
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500); // 80% supplier, 55% borrower

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Move forward 25 days (within epoch, >80% uptime)
        vm.warp(block.timestamp + 25 days);

        // Cross to next epoch
        vm.warp(block.timestamp + 10 days); // now 35 days from start

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Check epoch index snapshot was created
        uint256 snapshotIndex = tracker.epochIndexSnapshot(
            address(asset),
            address(rewardToken),
            0
        );
        assertGt(snapshotIndex, 0, "Epoch 0 should have snapshot");
    }

    function testCloseUserEpochsWhenEligible() public {
        // User becomes eligible at start
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Move to epoch 1
        vm.warp(block.timestamp + 31 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Move to epoch 2
        vm.warp(block.timestamp + 31 days);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        // Rewards should be accrued
        uint256 accrued = rewards.accrued(
            user,
            address(asset),
            address(rewardToken)
        );
        assertGt(accrued, 0, "User should have accrued rewards");
    }

    function testUndistributedWhenIneligible() public {
        // User is NOT eligible (supplierEligibleSince = 0)
        strategy.setSupplierEligibleSince(user, 0);
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 50 ether);

        // Move to epoch 1
        vm.warp(block.timestamp + 31 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 50 ether);

        // Move to epoch 2
        vm.warp(block.timestamp + 31 days);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        // No accrued rewards (ineligible)
        uint256 accrued_ = rewards.accrued(
            user,
            address(asset),
            address(rewardToken)
        );
        assertEq(
            accrued_,
            0,
            "Ineligible user should not have accrued rewards"
        );

        // Check undistributed was recorded (epoch 1 has the rewards,
        // epoch 0 has no rewards because userIndex was just initialized then)
        uint256 undist = rewards.undistributed(1, address(rewardToken));
        assertGt(undist, 0, "Should have undistributed rewards for epoch 1");
    }

    function testLazyCalculationAcrossMultipleEpochs() public {
        // User becomes eligible at start
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Move forward 5 epochs without any interaction
        vm.warp(block.timestamp + 5 * EPOCH_DURATION + 1 days);

        // Need to trigger snapshot first
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Move forward one more epoch so we can claim the previous epochs
        vm.warp(block.timestamp + EPOCH_DURATION + 1 days);

        // Now user claims
        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        // Should have accrued rewards for multiple epochs
        uint256 accrued_ = rewards.accrued(
            user,
            address(asset),
            address(rewardToken)
        );
        assertGt(accrued_, 0, "User should have accrued rewards across epochs");
    }

    function testFinalizationWhenUserExitsEligibility() public {
        // User becomes eligible at start
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Move forward 25 days (still in epoch 0)
        vm.warp(block.timestamp + 25 days);

        // Now user exits eligibility
        strategy.setSupplierEligibleSince(user, 0);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 0); // balance = 0, triggers exit

        // The finalization happens but epoch 0 hasn't closed yet (we're still in it)
        // So no rewards are distributed yet - that's correct behavior
    }

    function testEpochIndexSnapshotsCreated() public {
        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Epoch 0 snapshot shouldn't exist yet (we're still in epoch 0)
        uint256 epoch0Snapshot = tracker.epochIndexSnapshot(
            address(asset),
            address(rewardToken),
            0
        );
        assertEq(
            epoch0Snapshot,
            0,
            "Epoch 0 snapshot shouldn't exist in epoch 0"
        );

        // Move to epoch 1
        vm.warp(block.timestamp + 31 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Now epoch 0 snapshot should exist
        epoch0Snapshot = tracker.epochIndexSnapshot(
            address(asset),
            address(rewardToken),
            0
        );
        assertGt(
            epoch0Snapshot,
            0,
            "Epoch 0 snapshot should exist after crossing to epoch 1"
        );
    }

    function testUptimeThresholdCheck() public {
        // User becomes eligible halfway through epoch (15 days in)
        vm.warp(block.timestamp + 15 days);

        strategy.setSupplierEligibleSince(user, uint64(block.timestamp));
        strategy.setUptimeThresholds(8000, 5500); // 80% uptime required

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Move to epoch 1 (user had only 50% uptime in epoch 0 - not enough)
        vm.warp(block.timestamp + 20 days); // 35 days total from startTs

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 1_000 ether, 100 ether);

        // Move to epoch 2
        vm.warp(block.timestamp + 31 days);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);

        // Epoch 0: User only had 50% uptime but index was initialized in that epoch,
        //          so no rewards delta for epoch 0
        // Epoch 1: 100% uptime (continued from before) = accrued
        uint256 accrued_ = rewards.accrued(
            user,
            address(asset),
            address(rewardToken)
        );

        // Should have accrued for epoch 1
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
        tracker.handleAction(
            address(asset),
            userB,
            oldSupply,
            oldUserBBalance
        );

        vm.warp(block.timestamp + 16 days);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, 100 ether, 100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), userB, 100 ether, 0);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, user);
        tracker.closeUserEpochs(assets, userB);

        uint256 accruedUser = rewards.accrued(
            user,
            address(asset),
            address(rewardToken)
        );
        uint256 accruedUserB = rewards.accrued(
            userB,
            address(asset),
            address(rewardToken)
        );

        assertEq(
            accruedUser,
            100 ether,
            "user must receive the exact full-epoch TWAB reward"
        );
        assertEq(
            accruedUserB,
            50 ether,
            "userB must receive the exact half-epoch TWAB reward"
        );
        assertEq(
            accruedUser + accruedUserB,
            150 ether,
            "historical callback values must conserve the exact epoch TWAB sum"
        );
    }
}

contract MockStrategyEligibility is IKaskadStrategy {
    mapping(address => uint64) public supplierEligibleSinceMap;
    mapping(address => uint64) public borrowerEligibleSinceMap;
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

    function setUptimeThresholds(uint16 supplier, uint16 borrower) external {
        supplierUptimeThresholdBps = supplier;
        borrowerUptimeThresholdBps = borrower;
    }

    function syncParticipation(address) external override {}

    function userEpochState(
        address user
    )
        external
        view
        override
        returns (uint256, uint256, uint256, uint64, uint64, uint64, bool, bool)
    {
        uint64 s = supplierEligibleSinceMap[user];
        uint64 b = borrowerEligibleSinceMap[user];
        return (0, 0, 0, s, b, 0, s != 0, b != 0);
    }

    function isEligibleSupplier(
        address user,
        uint256
    ) external view override returns (bool) {
        return supplierEligibleSinceMap[user] != 0;
    }

    function isEligibleBorrower(
        address user,
        uint256
    ) external view override returns (bool) {
        return borrowerEligibleSinceMap[user] != 0;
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

    function supplyAdjustmentShareBpsGov()
        external
        pure
        override
        returns (uint16)
    {
        return 0;
    }

    function coreFundingShareBpsGov() external pure override returns (uint16) {
        return 0;
    }

    function milestoneTvlVsVestedBps() external pure override returns (uint16) {
        return 0;
    }

    function undistributedToNextEpochBps()
        external
        pure
        override
        returns (uint16)
    {
        return 0;
    }

    function getProtocolTVL() external pure override returns (uint256) {
        return 0;
    }

    function applyDecision(DecisionParams.Decision, uint16) external override {}

    function syncForVoting(address) external override {}

    function resetSupplierEligibility(address user) external override {
        supplierEligibleSinceMap[user] = 0;
    }

    function resetBorrowerEligibility(address user) external override {
        borrowerEligibleSinceMap[user] = 0;
    }

    function setActivityTracker(address) external override {}
}

contract MockRewardsForTracker {
    struct Accrued {
        uint256 value;
    }

    mapping(address => mapping(address => mapping(address => Accrued)))
        public data;
    mapping(uint256 => mapping(address => uint256))
        public undistributedPerEpoch;
    mapping(address => address) public rewardByAsset;
    mapping(address => uint8) public decByAsset;
    mapping(address => uint256) public indexByAsset;

    function setAsset(address asset_, address reward, uint8 dec) external {
        rewardByAsset[asset_] = reward;
        decByAsset[asset_] = dec;
    }

    function getAssetAvailableRewardsCount(
        address
    ) external pure returns (uint256) {
        return 1;
    }

    function getAssetReward(
        address asset_,
        uint256
    ) external view returns (address) {
        return rewardByAsset[asset_];
    }

    function getAssetDecimals(address asset_) external view returns (uint8) {
        return decByAsset[asset_];
    }

    function getRewardIndex(
        address asset_,
        address
    ) external view returns (uint256) {
        return indexByAsset[asset_];
    }

    function getCurrentRewardIndex(
        address asset_,
        address
    ) external view returns (uint256) {
        return indexByAsset[asset_];
    }

    function updateRewardIndexForTracker(
        address asset_,
        address,
        uint256,
        uint256 /* epochEndTimestamp */
    ) external returns (uint256) {
        indexByAsset[asset_] += 1e18;
        return indexByAsset[asset_];
    }

    function recordAccruedReward(
        address user,
        address asset_,
        address reward,
        uint256 amount
    ) external {
        data[user][asset_][reward].value += amount;
    }

    function recordUndistributed(
        uint256 epoch,
        address reward,
        uint256 amount
    ) external {
        undistributedPerEpoch[epoch][reward] += amount;
    }

    function accrued(
        address user,
        address asset_,
        address reward
    ) external view returns (uint256) {
        return data[user][asset_][reward].value;
    }

    function undistributed(
        uint256 epoch,
        address reward
    ) external view returns (uint256) {
        return undistributedPerEpoch[epoch][reward];
    }
}

/// @notice Mock for IScaledBalanceToken that the tracker will call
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
