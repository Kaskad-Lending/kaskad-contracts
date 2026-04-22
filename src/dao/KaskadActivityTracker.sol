// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IScaledBalanceToken} from "@aave-v3-origin/src/contracts/interfaces/IScaledBalanceToken.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";
import {IKaskadActivityTracker} from "../interfaces/IKaskadActivityTracker.sol";
import {KaskadRewardsController} from "../KaskadRewardsController.sol";

/// @title KaskadActivityTracker
/// @notice Tracks user activity and handles epoch-based reward distribution with lazy calculation
contract KaskadActivityTracker is EpochConfig, IKaskadActivityTracker {
    using SafeERC20 for IERC20;

    IKaskadStrategy public immutable STRATEGY;
    KaskadRewardsController public immutable REWARDS;

    /// @notice Global snapshots of reward indices at epoch end
    /// asset => reward => epochId => index
    mapping(address => mapping(address => mapping(uint256 => uint256))) public epochIndexSnapshot;

    /// @notice Last recorded epoch for each asset/reward pair
    mapping(address => mapping(address => uint256)) public lastSnapshotEpoch;

    /// @notice Cached epoch-start index for first user initialization
    /// @dev Stores index + 1 so zero remains the uninitialized sentinel.
    mapping(address => mapping(address => mapping(uint256 => uint256))) internal _epochStartIndexCache;

    /// @notice User rewards tracking
    /// user => asset => reward => UserRewards
    mapping(address => mapping(address => mapping(address => UserRewards))) public _userRewards;

    struct ProcessContext {
        address user;
        address asset;
        uint64 eligibleSince;
        uint256 assetUnit;
        uint256 currentEpoch;
        uint256 eligibleEpoch;
        uint16 threshold;
        uint16 supplierThreshold;
        uint16 borrowerThreshold;
        uint64 supplierSince;
        uint64 borrowerSince;
    }

    // ============ TWAB (Time-Weighted Average Balance) State ============
    // FIX for Issue #39: fair reward calculation using average balance per epoch

    /// @notice Running cumulative of balance × time (seconds) for each user/asset
    mapping(address => mapping(address => uint256)) public userBalTimeCumulative;

    /// @notice Timestamp of last TWAB update for each user/asset
    mapping(address => mapping(address => uint256)) public userTwabLastUpdate;

    /// @notice Cumulative value at each epoch start boundary
    /// user => asset => epochId => cumulative
    mapping(address => mapping(address => mapping(uint256 => uint256))) public userEpochStartCumulative;

    /// @notice Last epoch for which epoch start cumulative was recorded
    mapping(address => mapping(address => uint256)) public userTwabLastEpoch;

    // ============ TotalSupply TWAB State ============
    // FIX for Issue #39: track TWAB for totalSupply so index divisor matches user TWAB numerator

    /// @notice Running cumulative of totalSupply × time (seconds) for each asset
    mapping(address => uint256) public totalSupplyTimeCumulative;

    /// @notice Timestamp of last totalSupply TWAB update for each asset
    mapping(address => uint256) public totalSupplyTwabLastUpdate;

    /// @notice Cumulative value at each epoch start boundary
    /// asset => epochId => cumulative
    mapping(address => mapping(uint256 => uint256)) public totalSupplyEpochStartCumulative;

    /// @notice Last epoch for which totalSupply epoch start cumulative was recorded
    mapping(address => uint256) public totalSupplyTwabLastEpoch;

    // ============ TWAP TVL Oracle State ============

    /// @notice Checkpoint for historical TVL lookback
    struct TvlCheckpoint {
        uint64 timestamp;
        uint192 cumulative;
    }

    /// @notice Cumulative TVL × time (for TWAP calculation)
    uint256 public tvlCumulative;

    /// @notice Last recorded TVL value (used in next accumulation)
    uint256 public lastTvlValue;

    /// @notice Timestamp of last TVL update
    uint256 public lastTvlUpdateTime;

    /// @notice Ring buffer of daily checkpoints for 7-day TWAP
    TvlCheckpoint[8] public tvlCheckpoints;

    /// @notice Current index in checkpoint ring buffer
    uint8 public tvlCheckpointIndex;

    /// @notice Interval between checkpoints
    uint256 public constant TVL_CHECKPOINT_INTERVAL = 1 days;

    /// @notice TWAP lookback period
    uint256 public constant TWAP_PERIOD = 7 days;

    /// @notice Minimum staleness - ignores most recent data for flash loan protection
    uint256 public constant MIN_STALENESS = 1 hours;

    // ============ Errors ============

    error OnlyRewardsController();

    modifier onlyRewardsController() {
        if (msg.sender != address(REWARDS)) revert OnlyRewardsController();
        _;
    }

    constructor(
        IKaskadStrategy strategy_,
        KaskadRewardsController rewards_,
        uint256 epochStartTimestamp,
        uint256 epochDuration
    ) EpochConfig(epochStartTimestamp, epochDuration) {
        if (address(strategy_) == address(0) || address(rewards_) == address(0)) {
            revert ZeroAddress();
        }
        STRATEGY = strategy_;
        REWARDS = rewards_;
    }

    /// @notice Handle user action - called on every deposit/withdraw/borrow/repay
    function handleAction(address asset, address user, uint256 totalSupply, uint256 userBalance)
        external
        onlyRewardsController
    {
        uint256 currentEpoch = current();
        _updateTvlAccumulator();
        _maybeSnapshotPreviousEpoch(asset, currentEpoch);

        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);
        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(asset, r);
            UserRewards storage ur = _userRewards[user][asset][reward];
            if (!ur.initialized) {
                ur.userIndex = uint128(_getEpochStartIndexForInitialization(asset, reward, currentEpoch));
                ur.lastClaimedEpoch = uint64(currentEpoch);
                ur.initialized = true;
            }
        }

        _updateUserTwab(user, asset, currentEpoch, userBalance);
        _updateTotalSupplyTwab(asset, currentEpoch, totalSupply);
        _closeForAsset(user, asset, currentEpoch);
        (,,, uint64 oldSupplierSince, uint64 oldBorrowerSince,,,) = STRATEGY.userEpochState(user);
        STRATEGY.syncParticipation(user);
        (,,,,,, bool supplierEligible, bool borrowerEligible) = STRATEGY.userEpochState(user);
        if (oldSupplierSince != 0 && !supplierEligible) {
            _finalizeAllAssetsForUser(user, oldSupplierSince, true, currentEpoch);
            STRATEGY.resetSupplierEligibility(user);
        }
        if (oldBorrowerSince != 0 && !borrowerEligible) {
            _finalizeAllAssetsForUser(user, oldBorrowerSince, false, currentEpoch);
            STRATEGY.resetBorrowerEligibility(user);
        }
    }

    function _finalizeAllAssetsForUser(address user, uint64 eligibleSince, bool isSupplier, uint256 currentEpoch)
        internal
    {
        address[] memory assets = REWARDS.getAssetsList();
        ProcessContext memory ctx;
        ctx.user = user;
        ctx.eligibleSince = eligibleSince;
        ctx.currentEpoch = currentEpoch;
        ctx.eligibleEpoch = eligibleSince < START_TIMESTAMP ? 0 : (eligibleSince - START_TIMESTAMP) / DURATION;
        ctx.threshold = isSupplier ? STRATEGY.supplierUptimeThresholdBps() : STRATEGY.borrowerUptimeThresholdBps();

        for (uint256 i = 0; i < assets.length; ++i) {
            ctx.asset = assets[i];
            _maybeSnapshotPreviousEpoch(ctx.asset, currentEpoch);
            uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(ctx.asset);
            if (numRewards == 0) continue;
            ctx.assetUnit = 10 ** REWARDS.getAssetDecimals(ctx.asset);

            for (uint128 r = 0; r < numRewards; ++r) {
                address reward = REWARDS.getAssetReward(ctx.asset, r);
                _settleReward(ctx, reward, _userRewards[user][ctx.asset][reward]);
            }
        }

        emit EligibilityFinalized(user, address(0), eligibleSince, isSupplier);
    }

    function closeUserEpochs(address[] calldata assets, address user) external {
        uint256 currentEpoch = current();
        for (uint256 i = 0; i < assets.length; ++i) {
            address asset = assets[i];
            _updateUserTwab(user, asset, currentEpoch, IScaledBalanceToken(asset).scaledBalanceOf(user));
            _updateTotalSupplyTwab(asset, currentEpoch, IScaledBalanceToken(asset).scaledTotalSupply());
            _closeForAsset(user, asset, currentEpoch);
        }
    }

    function _closeForAsset(address user, address asset, uint256 currentEpoch) internal {
        _maybeSnapshotPreviousEpoch(asset, currentEpoch);
        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);
        if (numRewards == 0) return;

        ProcessContext memory ctx;
        ctx.user = user;
        ctx.asset = asset;
        ctx.currentEpoch = currentEpoch;
        ctx.assetUnit = 10 ** REWARDS.getAssetDecimals(asset);
        (,,, ctx.supplierSince, ctx.borrowerSince,,,) = STRATEGY.userEpochState(user);
        ctx.supplierThreshold = STRATEGY.supplierUptimeThresholdBps();
        ctx.borrowerThreshold = STRATEGY.borrowerUptimeThresholdBps();

        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(ctx.asset, r);
            UserRewards storage ur = _userRewards[ctx.user][ctx.asset][reward];
            if (!ur.initialized || ur.lastClaimedEpoch >= ctx.currentEpoch) continue;
            _settleReward(ctx, reward, ur);
        }
    }

    function _settleReward(ProcessContext memory ctx, address reward, UserRewards storage ur) internal {
        uint256 processedEpoch = ur.lastClaimedEpoch;
        if (ctx.eligibleSince != 0 && processedEpoch < ctx.eligibleEpoch) {
            processedEpoch = ctx.eligibleEpoch;
        }
        uint256 startIndex = ur.userIndex;

        while (processedEpoch < ctx.currentEpoch) {
            uint256 snapshotEpoch = _findNextSnapshot(ctx.asset, reward, processedEpoch, ctx.currentEpoch);
            if (snapshotEpoch == type(uint256).max) break;

            uint256 endIndex = epochIndexSnapshot[ctx.asset][reward][snapshotEpoch];
            if (endIndex > startIndex) {
                uint256 epochRewards =
                    (_getUserTwabForEpoch(ctx.user, ctx.asset, snapshotEpoch) * (endIndex - startIndex)) / ctx.assetUnit;
                bool eligible = ctx.eligibleSince == 0
                    ? _isUserEligibleForEpoch(ctx, snapshotEpoch)
                    : _checkEpochEligibility(ctx.eligibleSince, snapshotEpoch, ctx.threshold);
                _distributeEpochRewards(ctx.user, ctx.asset, reward, snapshotEpoch, epochRewards, eligible);
                startIndex = endIndex;
            }

            processedEpoch = snapshotEpoch + 1;
        }

        ur.userIndex = uint128(REWARDS.getRewardIndex(ctx.asset, reward));
        ur.lastClaimedEpoch = uint64(ctx.currentEpoch);
    }

    function _findNextSnapshot(address asset, address reward, uint256 fromEpoch, uint256 toEpoch)
        internal
        view
        returns (uint256)
    {
        for (uint256 e = fromEpoch; e < toEpoch; e++) {
            if (epochIndexSnapshot[asset][reward][e] != 0) {
                return e;
            }
        }
        return type(uint256).max;
    }

    function _maybeSnapshotPreviousEpoch(address asset, uint256 currentEpoch) internal {
        if (currentEpoch == 0) return;

        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);
        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(asset, r);
            if (lastSnapshotEpoch[asset][reward] < currentEpoch) _snapshotEpoch(asset, reward, currentEpoch);
        }
    }

    function _snapshotEpoch(address asset, address reward, uint256 currentEpoch) internal {
        for (uint256 e = lastSnapshotEpoch[asset][reward]; e < currentEpoch; ++e) {
            uint256 actualTotalSupply = _getTotalSupplyTwabForEpoch(asset, e);
            if (actualTotalSupply == 0) actualTotalSupply = IScaledBalanceToken(asset).scaledTotalSupply();
            uint256 index = REWARDS.updateRewardIndexForTracker(asset, reward, actualTotalSupply, EpochConfig.end(e));
            epochIndexSnapshot[asset][reward][e] = index;
            emit EpochIndexSnapshot(asset, reward, e, index);
            _epochStartIndexCache[asset][reward][e + 1] = index + 1;
        }
        lastSnapshotEpoch[asset][reward] = currentEpoch;
    }

    function _getEpochStartIndexForInitialization(address asset, address reward, uint256 epochId)
        internal
        returns (uint256)
    {
        uint256 cached = _epochStartIndexCache[asset][reward][epochId];
        if (cached != 0) {
            return cached - 1;
        }

        if (epochId > 0) {
            uint256 previousEpochIndex = epochIndexSnapshot[asset][reward][epochId - 1];
            if (previousEpochIndex != 0) {
                _epochStartIndexCache[asset][reward][epochId] = previousEpochIndex + 1;
                return previousEpochIndex;
            }
        }

        uint256 index = REWARDS.getRewardIndex(asset, reward);
        _epochStartIndexCache[asset][reward][epochId] = index + 1;
        return index;
    }

    function _isUserEligibleForEpoch(ProcessContext memory ctx, uint256 epochId) internal view returns (bool) {
        return (ctx.supplierSince != 0 && _checkEpochEligibility(ctx.supplierSince, epochId, ctx.supplierThreshold))
            || (ctx.borrowerSince != 0 && _checkEpochEligibility(ctx.borrowerSince, epochId, ctx.borrowerThreshold));
    }

    function _distributeEpochRewards(
        address user,
        address asset,
        address reward,
        uint256 epochId,
        uint256 epochRewards,
        bool eligible
    ) internal {
        if (epochRewards == 0) return;

        if (eligible) {
            REWARDS.recordAccruedReward(user, asset, reward, epochRewards);
        } else {
            REWARDS.recordUndistributed(reward, epochRewards);
        }
        emit EpochClosed(user, asset, reward, epochId, epochRewards, eligible);
    }

    function _checkEpochEligibility(uint64 eligibleSince, uint256 epochId, uint16 thresholdBps)
        internal
        view
        returns (bool)
    {
        if (eligibleSince == 0) return false;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        if (eligibleSince >= epochEnd) return false;
        uint256 effectiveStart = eligibleSince > epochStart ? eligibleSince : epochStart;
        uint256 effectiveEnd = block.timestamp < epochEnd ? block.timestamp : epochEnd;
        if (effectiveStart >= effectiveEnd) return false;
        return ((effectiveEnd - effectiveStart) * 10000) / EpochConfig.DURATION >= thresholdBps;
    }

    // ============ TWAB Functions (Issue #39 Fix) ============

    function _updateUserTwab(address user, address asset, uint256 currentEpoch, uint256 currentBalance) internal {
        uint256 lastUpdate = userTwabLastUpdate[user][asset];

        if (lastUpdate == 0) {
            userTwabLastUpdate[user][asset] = block.timestamp;
            userEpochStartCumulative[user][asset][currentEpoch] = 0;
            userTwabLastEpoch[user][asset] = currentEpoch;
            return;
        }

        uint256 cumBefore = userBalTimeCumulative[user][asset];
        uint256 elapsed = block.timestamp - lastUpdate;

        uint256 lastEpoch = userTwabLastEpoch[user][asset];
        if (currentEpoch > lastEpoch) {
            for (uint256 e = lastEpoch + 1; e <= currentEpoch; e++) {
                uint256 epochStart = EpochConfig.start(e);
                userEpochStartCumulative[user][asset][e] = cumBefore + currentBalance * (epochStart - lastUpdate);
            }
            userTwabLastEpoch[user][asset] = currentEpoch;
        }

        userBalTimeCumulative[user][asset] = cumBefore + currentBalance * elapsed;
        userTwabLastUpdate[user][asset] = block.timestamp;
    }

    /// @notice Get time-weighted average balance for a user/asset during a specific epoch
    function _getUserTwabForEpoch(address user, address asset, uint256 epochId) internal view returns (uint256) {
        uint256 lastUpdate = userTwabLastUpdate[user][asset];
        if (lastUpdate == 0) return 0;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        uint256 cumStored = userBalTimeCumulative[user][asset];
        uint256 lastEpoch = userTwabLastEpoch[user][asset];
        uint256 currentBalance = IScaledBalanceToken(asset).scaledBalanceOf(user);

        uint256 cumAtStart;
        if (epochId <= lastEpoch) {
            cumAtStart = userEpochStartCumulative[user][asset][epochId];
        } else if (lastUpdate <= epochStart) {
            cumAtStart = cumStored + currentBalance * (epochStart - lastUpdate);
        } else {
            cumAtStart = 0;
        }

        uint256 cumAtEnd;
        if (epochId + 1 <= lastEpoch) {
            cumAtEnd = userEpochStartCumulative[user][asset][epochId + 1];
        } else if (lastUpdate >= epochEnd) {
            cumAtEnd = cumStored - currentBalance * (lastUpdate - epochEnd);
        } else {
            cumAtEnd = cumStored + currentBalance * (epochEnd - lastUpdate);
        }

        if (cumAtEnd <= cumAtStart) return 0;
        return (cumAtEnd - cumAtStart) / DURATION;
    }

    function _updateTotalSupplyTwab(address asset, uint256 currentEpoch, uint256 currentTotalSupply) internal {
        uint256 lastUpdate = totalSupplyTwabLastUpdate[asset];

        if (lastUpdate == 0) {
            totalSupplyTwabLastUpdate[asset] = block.timestamp;
            totalSupplyEpochStartCumulative[asset][currentEpoch] = 0;
            totalSupplyTwabLastEpoch[asset] = currentEpoch;
            return;
        }

        uint256 cumBefore = totalSupplyTimeCumulative[asset];
        uint256 elapsed = block.timestamp - lastUpdate;

        uint256 lastEpoch = totalSupplyTwabLastEpoch[asset];
        if (currentEpoch > lastEpoch) {
            for (uint256 e = lastEpoch + 1; e <= currentEpoch; e++) {
                uint256 epochStart = EpochConfig.start(e);
                totalSupplyEpochStartCumulative[asset][e] = cumBefore + currentTotalSupply * (epochStart - lastUpdate);
            }
            totalSupplyTwabLastEpoch[asset] = currentEpoch;
        }

        totalSupplyTimeCumulative[asset] = cumBefore + currentTotalSupply * elapsed;
        totalSupplyTwabLastUpdate[asset] = block.timestamp;
    }

    /// @notice Get time-weighted average totalSupply for an asset during a specific epoch
    function _getTotalSupplyTwabForEpoch(address asset, uint256 epochId) internal view returns (uint256) {
        uint256 lastUpdate = totalSupplyTwabLastUpdate[asset];
        if (lastUpdate == 0) return 0;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        uint256 cumStored = totalSupplyTimeCumulative[asset];
        uint256 lastEpoch = totalSupplyTwabLastEpoch[asset];
        uint256 currentTotalSupply = IScaledBalanceToken(asset).scaledTotalSupply();

        uint256 cumAtStart;
        if (epochId <= lastEpoch) {
            cumAtStart = totalSupplyEpochStartCumulative[asset][epochId];
        } else if (lastUpdate <= epochStart) {
            cumAtStart = cumStored + currentTotalSupply * (epochStart - lastUpdate);
        } else {
            cumAtStart = 0;
        }

        uint256 cumAtEnd;
        if (epochId + 1 <= lastEpoch) {
            cumAtEnd = totalSupplyEpochStartCumulative[asset][epochId + 1];
        } else if (lastUpdate >= epochEnd) {
            cumAtEnd = cumStored - currentTotalSupply * (lastUpdate - epochEnd);
        } else {
            cumAtEnd = cumStored + currentTotalSupply * (epochEnd - lastUpdate);
        }

        if (cumAtEnd <= cumAtStart) return 0;
        return (cumAtEnd - cumAtStart) / DURATION;
    }

    // ============ TWAP TVL Oracle Functions ============

    /// @notice Update the TVL accumulator - called on every user action
    /// @dev Uses previous TVL value for accumulation to prevent flash loan manipulation
    function _updateTvlAccumulator() internal {
        uint256 elapsed = block.timestamp - lastTvlUpdateTime;
        if (elapsed == 0) return;

        // Accumulate OLD TVL × elapsed time (not current TVL!)
        // This means flash loans in current tx don't affect the cumulative
        if (lastTvlUpdateTime > 0) {
            tvlCumulative += lastTvlValue * elapsed;
        }

        // Snapshot current TVL for NEXT accumulation
        lastTvlValue = STRATEGY.getProtocolTVL();
        lastTvlUpdateTime = block.timestamp;

        // Record daily checkpoint for historical lookback
        TvlCheckpoint storage lastCp = tvlCheckpoints[tvlCheckpointIndex];
        if (block.timestamp >= uint256(lastCp.timestamp) + TVL_CHECKPOINT_INTERVAL || lastCp.timestamp == 0) {
            tvlCheckpointIndex = (tvlCheckpointIndex + 1) % 8;
            tvlCheckpoints[tvlCheckpointIndex] =
                TvlCheckpoint({timestamp: uint64(block.timestamp), cumulative: uint192(tvlCumulative)});
        }
    }

    /// @notice Find the checkpoint closest to (but before) a target timestamp
    /// @param targetTime The timestamp to find a checkpoint before
    /// @return timestamp The checkpoint timestamp (0 if not found)
    /// @return cumulative The cumulative value at that checkpoint
    function _findCheckpointBefore(uint256 targetTime) internal view returns (uint256 timestamp, uint256 cumulative) {
        uint256 bestTime = 0;
        uint256 bestCumulative = 0;

        for (uint8 i = 0; i < 8; i++) {
            TvlCheckpoint storage cp = tvlCheckpoints[i];
            uint256 cpTime = uint256(cp.timestamp);

            if (cpTime > 0 && cpTime <= targetTime && cpTime > bestTime) {
                bestTime = cpTime;
                bestCumulative = uint256(cp.cumulative);
            }
        }

        return (bestTime, bestCumulative);
    }

    /// @notice Get Time-Weighted Average TVL over the TWAP period
    /// @dev Returns 0 if insufficient history. Uses staleness threshold to ignore recent data.
    /// @return Average TVL over the period, or 0 if not enough data
    function getTwapTVL() external view returns (uint256) {
        // Find checkpoint approximately TWAP_PERIOD ago
        uint256 targetTime = block.timestamp - TWAP_PERIOD;
        (uint256 pastTime, uint256 pastCumulative) = _findCheckpointBefore(targetTime);

        // Need at least one historical checkpoint
        if (pastTime == 0) return 0;

        // Calculate current cumulative, but ignore data from last MIN_STALENESS
        // This protects against flash loan manipulation
        uint256 safeTime = block.timestamp > MIN_STALENESS ? block.timestamp - MIN_STALENESS : 0;

        // If last update was after safe time, use last update time
        if (lastTvlUpdateTime > safeTime) {
            safeTime = lastTvlUpdateTime;
        }

        // Can't calculate if safe time is before our past checkpoint
        if (safeTime <= pastTime) return 0;

        // Calculate cumulative up to safe time
        uint256 elapsed = safeTime - lastTvlUpdateTime;
        uint256 currentCumulative = tvlCumulative;
        if (elapsed > 0 && lastTvlUpdateTime > 0) {
            currentCumulative += lastTvlValue * elapsed;
        }

        // TWAP = (cumulative_now - cumulative_past) / time_delta
        uint256 timeDelta = safeTime - pastTime;
        return (currentCumulative - pastCumulative) / timeDelta;
    }

    /// @notice Check if TWAP oracle has enough history
    function hasTwapHistory() external view returns (bool) {
        uint256 targetTime = block.timestamp - TWAP_PERIOD;
        (uint256 pastTime,) = _findCheckpointBefore(targetTime);
        return pastTime > 0;
    }
}
