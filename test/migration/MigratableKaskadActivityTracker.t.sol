// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {MigratableKaskadActivityTracker} from "../../src/migration/MigratableKaskadActivityTracker.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";

contract MigratableKaskadActivityTrackerTest is Test {
    address internal constant REWARD = address(0xBEEF);

    address internal alice = address(0xA11CE);
    uint256 internal startTs;

    MigrationMockStrategy internal strategy;
    MigrationMockRewards internal rewards;
    MigrationMockScaledToken internal assetA;
    MigrationMockScaledToken internal assetB;
    MigratableKaskadActivityTracker internal tracker;

    function setUp() public {
        startTs = 100 days;
        vm.warp(startTs);

        strategy = new MigrationMockStrategy();
        rewards = new MigrationMockRewards();
        assetA = new MigrationMockScaledToken();
        assetB = new MigrationMockScaledToken();

        rewards.setAsset(address(assetA), REWARD, 18);
        rewards.setAsset(address(assetB), REWARD, 18);

        tracker = new MigratableKaskadActivityTracker(
            strategy,
            KaskadRewardsController(address(rewards)),
            startTs,
            address(this)
        );
    }

    function testForceSetEpochSnapshotSeedsEpochStartCacheForNextEpoch() public {
        uint256 migratedIndex = 7e18;

        rewards.setStoredIndex(address(assetA), REWARD, 13e18);
        tracker.forceSetEpochSnapshot(address(assetA), REWARD, 0, migratedIndex);

        vm.warp(startTs + 30 days + 1 days);
        assetA.setBalance(alice, 100e18);
        assetA.setTotalSupply(100e18);
        strategy.setSupplierEligibleSince(alice, uint64(block.timestamp));
        strategy.setUptimeThresholds(0, 0);

        _handleAction(address(assetA), alice);

        (
            uint64 lastClaimedEpoch,
            uint128 userIndex,
            bool initialized
        ) = tracker._userRewards(alice, address(assetA), REWARD);

        assertTrue(initialized);
        assertEq(lastClaimedEpoch, 1);
        assertEq(uint256(userIndex), migratedIndex);
        assertEq(tracker.lastSnapshotEpoch(address(assetA), REWARD), 1);
    }

    function testBatchForceSetEpochSnapshotUsesSentinelForAllAssets() public {
        address[] memory assets = new address[](2);
        assets[0] = address(assetA);
        assets[1] = address(assetB);

        uint256[] memory indices = new uint256[](2);
        indices[0] = 11e18;
        indices[1] = 17e18;

        rewards.setStoredIndex(address(assetA), REWARD, 29e18);
        rewards.setStoredIndex(address(assetB), REWARD, 31e18);

        tracker.batchForceSetEpochSnapshot(assets, REWARD, 2, indices);

        vm.warp(startTs + (3 * 30 days) + 1 days);
        strategy.setSupplierEligibleSince(alice, uint64(block.timestamp));
        strategy.setUptimeThresholds(0, 0);

        assetA.setBalance(alice, 100e18);
        assetA.setTotalSupply(100e18);
        _handleAction(address(assetA), alice);

        assetB.setBalance(alice, 50e18);
        assetB.setTotalSupply(50e18);
        _handleAction(address(assetB), alice);

        (, uint128 userIndexA, ) = tracker._userRewards(
            alice,
            address(assetA),
            REWARD
        );
        (, uint128 userIndexB, ) = tracker._userRewards(
            alice,
            address(assetB),
            REWARD
        );

        assertEq(tracker.lastSnapshotEpoch(address(assetA), REWARD), 3);
        assertEq(tracker.lastSnapshotEpoch(address(assetB), REWARD), 3);
        assertEq(uint256(userIndexA), indices[0]);
        assertEq(uint256(userIndexB), indices[1]);
    }

    function _handleAction(address asset, address user) internal {
        MigrationMockScaledToken token = MigrationMockScaledToken(asset);
        uint256 totalSupply = token.scaledTotalSupply();
        uint256 balance = token.scaledBalanceOf(user);

        vm.prank(address(rewards));
        tracker.handleAction(asset, user, totalSupply, balance);
    }
}

contract MigrationMockStrategy is IKaskadStrategy {
    mapping(address => uint64) public supplierEligibleSinceMap;
    mapping(address => uint64) public borrowerEligibleSinceMap;

    uint16 public supplierUptimeThresholdBps = 8000;
    uint16 public borrowerUptimeThresholdBps = 5500;

    function setSupplierEligibleSince(address user, uint64 ts) external {
        supplierEligibleSinceMap[user] = ts;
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
        uint64 supplierSince = supplierEligibleSinceMap[user];
        uint64 borrowerSince = borrowerEligibleSinceMap[user];
        return (
            0,
            0,
            0,
            supplierSince,
            borrowerSince,
            0,
            supplierSince != 0,
            borrowerSince != 0
        );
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

    function cachedTVL() external pure override returns (uint256) {
        return 0;
    }

    function supplierDepositMinUsd() external pure override returns (uint256) {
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

contract MigrationMockRewards {
    struct RewardState {
        uint256 index;
        uint8 decimals;
        address reward;
    }

    mapping(address => RewardState) public rewardStateByAsset;

    function setAsset(address asset, address reward, uint8 decimals) external {
        rewardStateByAsset[asset] = RewardState({
            index: 0,
            decimals: decimals,
            reward: reward
        });
    }

    function setStoredIndex(
        address asset,
        address,
        uint256 index
    ) external {
        rewardStateByAsset[asset].index = index;
    }

    function getAssetAvailableRewardsCount(
        address
    ) external pure returns (uint256) {
        return 1;
    }

    function getAssetReward(
        address asset,
        uint256
    ) external view returns (address) {
        return rewardStateByAsset[asset].reward;
    }

    function getAssetDecimals(address asset) external view returns (uint8) {
        return rewardStateByAsset[asset].decimals;
    }

    function getRewardIndex(
        address asset,
        address
    ) external view returns (uint256) {
        return rewardStateByAsset[asset].index;
    }

    function getCurrentRewardIndex(
        address asset,
        address
    ) external view returns (uint256) {
        return rewardStateByAsset[asset].index;
    }

    function updateRewardIndexForTracker(
        address asset,
        address,
        uint256,
        uint256
    ) external returns (uint256) {
        return rewardStateByAsset[asset].index;
    }

    function recordAccruedReward(
        address,
        address,
        address,
        uint256
    ) external {}

    function recordUndistributed(uint256, address, uint256) external {}

    function getAssetsList() external pure returns (address[] memory assets) {
        assets = new address[](0);
    }
}

contract MigrationMockScaledToken {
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
