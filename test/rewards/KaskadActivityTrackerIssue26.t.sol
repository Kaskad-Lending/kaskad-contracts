// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";

contract KaskadActivityTrackerIssue26Test is Test {
    uint256 internal constant EPOCH_DURATION = 30 days;
    uint256 internal constant EMISSION_PER_SECOND = 1e18;
    address internal constant REWARD = address(0xBEEF);

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    uint256 internal startTs;

    Issue26MockStrategy internal strategy;
    Issue26MockRewards internal rewards;
    Issue26MockScaledToken internal asset;
    KaskadActivityTracker internal tracker;

    function setUp() public {
        startTs = 100 days;
        vm.warp(startTs);

        strategy = new Issue26MockStrategy();
        rewards = new Issue26MockRewards();
        asset = new Issue26MockScaledToken();

        rewards.setAsset(
            address(asset),
            REWARD,
            18,
            startTs,
            EMISSION_PER_SECOND
        );

        tracker = new KaskadActivityTracker(
            strategy,
            KaskadRewardsController(address(rewards)),
            startTs
        );
    }

    function testMidEpochFirstDepositUsesEpochStartCache() public {
        asset.setBalance(bob, 100e18);
        asset.setTotalSupply(100e18);
        strategy.setUptimeThresholds(0, 0);

        _handleAction(bob);

        vm.warp(startTs + 10 days);
        rewards.simulateEmissionConfigUpdate(
            address(asset),
            100e18,
            EMISSION_PER_SECOND
        );
        uint256 storedIndexAfterMidEpochUpdate = rewards.getRewardIndex(
            address(asset),
            REWARD
        );
        assertGt(storedIndexAfterMidEpochUpdate, 0);

        uint256 depositTs = startTs + 15 days;
        vm.warp(depositTs);

        asset.setBalance(bob, 0);
        asset.setBalance(alice, 100e18);
        asset.setTotalSupply(100e18);
        strategy.setSupplierEligibleSince(alice, uint64(depositTs));

        _handleAction(alice);

        (
            uint64 lastClaimedEpoch,
            uint128 userIndex,
            bool initialized
        ) = tracker._userRewards(alice, address(asset), REWARD);

        assertTrue(initialized);
        assertEq(lastClaimedEpoch, 0);
        assertEq(uint256(userIndex), 0);
        assertLt(
            uint256(userIndex),
            rewards.getRewardIndex(address(asset), REWARD)
        );
        assertGt(
            rewards.getCurrentRewardIndex(address(asset), REWARD),
            rewards.getRewardIndex(address(asset), REWARD)
        );

        vm.warp(_epochEnd(0) + 5 days);
        _handleAction(alice);

        uint256 expectedReward = EMISSION_PER_SECOND * 15 days;
        uint256 accrued = rewards.accrued(alice, address(asset), REWARD);

        assertEq(rewards.updateCallCount(), 1);
        assertEq(rewards.updateTotalSupplies(0), 100e18);
        assertEq(accrued, expectedReward);
    }

    function _handleAction(address user) internal {
        uint256 totalSupply = asset.scaledTotalSupply();
        uint256 userBalance = asset.scaledBalanceOf(user);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), user, totalSupply, userBalance);
    }

    function _epochStart(uint256 epoch) internal view returns (uint256) {
        return startTs + epoch * EPOCH_DURATION;
    }

    function _epochEnd(uint256 epoch) internal view returns (uint256) {
        return _epochStart(epoch + 1);
    }
}

contract Issue26MockStrategy is IKaskadStrategy {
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

contract Issue26MockRewards {
    struct RewardState {
        uint256 index;
        uint256 lastUpdateTimestamp;
        uint256 emissionPerSecond;
        uint8 decimals;
        address reward;
    }

    mapping(address => RewardState) public rewardStateByAsset;
    mapping(address => mapping(address => mapping(address => uint256)))
        public accruedByUser;
    mapping(uint256 => mapping(address => uint256)) public undistributedByEpoch;

    uint256[] public updateEpochEnds;
    uint256[] public updateTotalSupplies;

    function setAsset(
        address asset,
        address reward,
        uint8 decimals,
        uint256 lastUpdateTimestamp,
        uint256 emissionPerSecond
    ) external {
        rewardStateByAsset[asset] = RewardState({
            index: 0,
            lastUpdateTimestamp: lastUpdateTimestamp,
            emissionPerSecond: emissionPerSecond,
            decimals: decimals,
            reward: reward
        });
    }

    function updateCallCount() external view returns (uint256) {
        return updateEpochEnds.length;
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
        RewardState memory state = rewardStateByAsset[asset];
        uint256 totalSupply = Issue26MockScaledToken(asset).scaledTotalSupply();
        return _previewIndex(state, totalSupply, block.timestamp);
    }

    function updateRewardIndexForTracker(
        address asset,
        address,
        uint256 totalSupply,
        uint256 epochEndTimestamp
    ) external returns (uint256) {
        RewardState storage state = rewardStateByAsset[asset];
        uint256 effectiveTimestamp = _effectiveTimestamp(
            state.lastUpdateTimestamp,
            epochEndTimestamp
        );

        state.index = _previewIndex(state, totalSupply, effectiveTimestamp);
        state.lastUpdateTimestamp = effectiveTimestamp;

        updateEpochEnds.push(epochEndTimestamp);
        updateTotalSupplies.push(totalSupply);

        return state.index;
    }

    function simulateEmissionConfigUpdate(
        address asset,
        uint256 totalSupply,
        uint256 newEmissionPerSecond
    ) external {
        RewardState storage state = rewardStateByAsset[asset];
        state.index = _previewIndex(state, totalSupply, block.timestamp);
        state.lastUpdateTimestamp = block.timestamp;
        state.emissionPerSecond = newEmissionPerSecond;
    }

    function recordAccruedReward(
        address user,
        address asset,
        address reward,
        uint256 amount
    ) external {
        accruedByUser[user][asset][reward] += amount;
    }

    function recordUndistributed(
        uint256 epoch,
        address reward,
        uint256 amount
    ) external {
        undistributedByEpoch[epoch][reward] += amount;
    }

    function accrued(
        address user,
        address asset,
        address reward
    ) external view returns (uint256) {
        return accruedByUser[user][asset][reward];
    }

    function undistributed(
        uint256 epoch,
        address reward
    ) external view returns (uint256) {
        return undistributedByEpoch[epoch][reward];
    }

    function getAssetsList() external pure returns (address[] memory assets) {
        assets = new address[](0);
    }

    function _previewIndex(
        RewardState memory state,
        uint256 totalSupply,
        uint256 targetTimestamp
    ) internal pure returns (uint256) {
        if (
            totalSupply == 0 ||
            state.emissionPerSecond == 0 ||
            targetTimestamp <= state.lastUpdateTimestamp
        ) {
            return state.index;
        }

        uint256 timeDelta = targetTimestamp - state.lastUpdateTimestamp;
        return
            state.index +
            (state.emissionPerSecond * timeDelta * 1e18) /
            totalSupply;
    }

    function _effectiveTimestamp(
        uint256 lastUpdateTimestamp,
        uint256 epochEndTimestamp
    ) internal view returns (uint256) {
        if (
            epochEndTimestamp == 0 ||
            lastUpdateTimestamp > epochEndTimestamp ||
            block.timestamp <= epochEndTimestamp
        ) {
            return block.timestamp;
        }

        return epochEndTimestamp;
    }
}

contract Issue26MockScaledToken {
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
