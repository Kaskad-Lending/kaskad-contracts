// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    IScaledBalanceToken
} from "@aave-v3-origin/src/contracts/interfaces/IScaledBalanceToken.sol";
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
    mapping(address => mapping(address => mapping(uint256 => uint256)))
        public epochIndexSnapshot;

    /// @notice Last recorded epoch for each asset/reward pair
    mapping(address => mapping(address => uint256)) public lastSnapshotEpoch;

    /// @notice User rewards tracking
    /// user => asset => reward => UserRewards
    mapping(address => mapping(address => mapping(address => UserRewards)))
        public _userRewards;

    /// @dev Internal struct to pass processing context
    struct ProcessContext {
        address user;
        address asset;
        uint64 eligibleSince;
        uint256 userBalance;
        uint256 assetUnit;
        uint256 currentEpoch;
        uint256 totalSupply;
        uint256 eligibleEpoch;
        uint16 threshold;
        uint16 supplierThreshold;
        uint16 borrowerThreshold;
        uint64 supplierSince;
        uint64 borrowerSince;
    }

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
        uint256 epochStartTimestamp
    ) EpochConfig(epochStartTimestamp) {
        if (
            address(strategy_) == address(0) || address(rewards_) == address(0)
        ) {
            revert ZeroAddress();
        }
        STRATEGY = strategy_;
        REWARDS = rewards_;
    }

    /// @notice Handle user action - called on every deposit/withdraw/borrow/repay
    function handleAction(
        address asset,
        address user,
        uint256 totalSupply,
        uint256
    ) external onlyRewardsController {
        uint256 currentEpoch = current();

        // 0. Update TWAP TVL accumulator (uses previous TVL, flash-loan resistant)
        _updateTvlAccumulator();

        // 1. Initialize user index FIRST - before snapshot updates the global index
        //    This ensures userIndex captures the index BEFORE the snapshot update,
        //    so (snapshotIndex - userIndex) > 0 when claiming rewards.
        _initializeUserIndexIfNeeded(user, asset, currentEpoch);

        // 2. Snapshot previous epoch indices if needed (this updates global index)
        _maybeSnapshotPreviousEpoch(asset, currentEpoch, totalSupply);

        // 2.5 Seal past epochs using pre-transfer balance (flash loan protection)
        //     handleAction is called BEFORE balance update, so scaledBalanceOf
        //     returns the OLD balance. This locks in correct rewards before
        //     the balance changes.
        _closeForAsset(user, asset, currentEpoch);

        // 3. Get eligibility BEFORE sync
        (
            ,
            ,
            ,
            uint64 oldSupplierSince,
            uint64 oldBorrowerSince,
            ,
            ,

        ) = STRATEGY.userEpochState(user);

        // 4. Sync participation (updates position data, sets eligibility flag)
        STRATEGY.syncParticipation(user);

        // 5. Get eligibility status AFTER sync (check flag, not timestamp)
        (, , , , , , bool supplierEligible, bool borrowerEligible) = STRATEGY
            .userEpochState(user);

        // 6. If user WAS eligible but no longer meets threshold - finalize rewards then reset
        if (oldSupplierSince != 0 && !supplierEligible) {
            _finalizeAllAssetsForUser(
                user,
                oldSupplierSince,
                true,
                currentEpoch
            );
            // Reset eligibility AFTER rewards are finalized
            STRATEGY.resetSupplierEligibility(user);
        }
        // 7. If user WAS borrower-eligible but no longer meets threshold
        if (oldBorrowerSince != 0 && !borrowerEligible) {
            _finalizeAllAssetsForUser(
                user,
                oldBorrowerSince,
                false,
                currentEpoch
            );
            // Reset eligibility AFTER rewards are finalized
            STRATEGY.resetBorrowerEligibility(user);
        }
    }

    /// @notice Finalize rewards for all configured assets when user exits eligibility
    function _finalizeAllAssetsForUser(
        address user,
        uint64 eligibleSince,
        bool isSupplier,
        uint256 currentEpoch
    ) internal {
        address[] memory assets = REWARDS.getAssetsList();

        for (uint256 i = 0; i < assets.length; ++i) {
            address assetAddr = assets[i];
            uint256 assetTotalSupply = IScaledBalanceToken(assetAddr)
                .scaledTotalSupply();

            // Snapshot if needed for this asset
            _maybeSnapshotPreviousEpoch(
                assetAddr,
                currentEpoch,
                assetTotalSupply
            );

            // Finalize rewards for this asset
            _finalizeUserRewards(
                user,
                assetAddr,
                eligibleSince,
                isSupplier,
                assetTotalSupply,
                currentEpoch
            );
        }

        emit EligibilityFinalized(user, address(0), eligibleSince, isSupplier);
    }

    /// @notice Initialize user index for all rewards if this is first interaction
    function _initializeUserIndexIfNeeded(
        address user,
        address asset,
        uint256 currentEpoch
    ) internal {
        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);
        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(asset, r);
            UserRewards storage ur = _userRewards[user][asset][reward];

            if (!ur.initialized) {
                ur.userIndex = uint128(REWARDS.getRewardIndex(asset, reward));
                ur.lastClaimedEpoch = uint64(currentEpoch);
                ur.initialized = true;
            }
        }
    }

    /// @notice Close user epochs and claim rewards - called before claim
    function closeUserEpochs(address[] calldata assets, address user) external {
        uint256 currentEpoch = current();
        for (uint256 i = 0; i < assets.length; ++i) {
            _closeForAsset(user, assets[i], currentEpoch);
        }
    }

    /// @notice Close past epochs for a single asset using current balance
    /// @dev When called from handleAction, scaledBalanceOf returns the pre-transfer
    ///      balance (Aave calls handleAction BEFORE updating balances). This ensures
    ///      rewards for past epochs are calculated with the correct historical balance.
    function _closeForAsset(
        address user,
        address asset,
        uint256 currentEpoch
    ) internal {
        uint256 totalSupply = IScaledBalanceToken(asset).scaledTotalSupply();
        uint256 userBalance = IScaledBalanceToken(asset).scaledBalanceOf(user);
        uint256 assetUnit = 10 ** REWARDS.getAssetDecimals(asset);

        _maybeSnapshotPreviousEpoch(asset, currentEpoch, totalSupply);

        ProcessContext memory ctx;
        ctx.user = user;
        ctx.asset = asset;
        ctx.currentEpoch = currentEpoch;
        ctx.totalSupply = totalSupply;
        ctx.userBalance = userBalance;
        ctx.assetUnit = assetUnit;
        (, , , ctx.supplierSince, ctx.borrowerSince, , , ) = STRATEGY
            .userEpochState(user);
        ctx.supplierThreshold = STRATEGY.supplierUptimeThresholdBps();
        ctx.borrowerThreshold = STRATEGY.borrowerUptimeThresholdBps();

        _processAssetRewards(ctx);
    }

    /// @notice Process all rewards for an asset
    function _processAssetRewards(ProcessContext memory ctx) internal {
        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(ctx.asset);
        if (numRewards == 0) return;

        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(ctx.asset, r);
            UserRewards storage ur = _userRewards[ctx.user][ctx.asset][reward];

            // Skip if never initialized or already processed
            if (!ur.initialized || ur.lastClaimedEpoch >= ctx.currentEpoch)
                continue;

            _processEpochsForReward(ctx, reward, ur);
        }
    }

    /// @notice Process epochs for a single reward
    /// @dev Uses snapshot-based processing: finds next available snapshot and attributes
    ///      rewards to that snapshot epoch's eligibility check
    function _processEpochsForReward(
        ProcessContext memory ctx,
        address reward,
        UserRewards storage ur
    ) internal {
        uint256 processedEpoch = ur.lastClaimedEpoch;
        uint256 startIndex = ur.userIndex;

        // Process each snapshot found in the range
        while (processedEpoch < ctx.currentEpoch) {
            uint256 snapshotEpoch = _findNextSnapshot(
                ctx.asset,
                reward,
                processedEpoch,
                ctx.currentEpoch
            );
            if (snapshotEpoch == type(uint256).max) break;

            uint256 endIndex = epochIndexSnapshot[ctx.asset][reward][
                snapshotEpoch
            ];
            if (endIndex > startIndex) {
                uint256 epochRewards = (ctx.userBalance *
                    (endIndex - startIndex)) / ctx.assetUnit;
                // Check eligibility for the snapshot epoch (when index was recorded)
                bool eligible = _isUserEligibleForEpoch(ctx, snapshotEpoch);
                _distributeEpochRewards(
                    ctx.user,
                    ctx.asset,
                    reward,
                    snapshotEpoch,
                    epochRewards,
                    eligible
                );
                startIndex = endIndex;
            }

            processedEpoch = snapshotEpoch + 1;
        }

        ur.userIndex = uint128(REWARDS.getRewardIndex(ctx.asset, reward));
        ur.lastClaimedEpoch = uint64(ctx.currentEpoch);
    }

    /// @notice Find the next epoch with a snapshot starting from fromEpoch
    /// @return The epoch with snapshot, or type(uint256).max if none found
    function _findNextSnapshot(
        address asset,
        address reward,
        uint256 fromEpoch,
        uint256 toEpoch
    ) internal view returns (uint256) {
        for (uint256 e = fromEpoch; e < toEpoch; e++) {
            if (epochIndexSnapshot[asset][reward][e] != 0) {
                return e;
            }
        }
        return type(uint256).max;
    }

    /// @notice Snapshot previous epoch indices if we crossed an epoch boundary
    function _maybeSnapshotPreviousEpoch(
        address asset,
        uint256 currentEpoch,
        uint256 totalSupply
    ) internal {
        if (currentEpoch == 0) return;

        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);

        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(asset, r);
            uint256 lastSnapshot = lastSnapshotEpoch[asset][reward];

            // Need to snapshot if last snapshot is before previous epoch
            if (
                currentEpoch > 0 &&
                (lastSnapshot < currentEpoch - 1 || lastSnapshot == 0)
            ) {
                _snapshotEpoch(asset, reward, totalSupply, currentEpoch);
            }
        }
    }

    /// @notice Record snapshot for the most recent completed epoch
    /// @dev Only snapshots the last epoch, not all missed epochs.
    ///      Rewards accumulated during skipped epochs are attributed to this snapshot epoch.
    ///      This ensures eligibility is checked at the time rewards are realized.
    /// @dev We fetch current totalSupply directly from the token because IncentivizedERC20
    ///      passes oldTotalSupply to handleAction, which is 0 on the first mint.
    ///      By the time handleAction is called, the actual _totalSupply is already updated.
    function _snapshotEpoch(
        address asset,
        address reward,
        uint256 /* totalSupply - ignored, we fetch current value */,
        uint256 currentEpoch
    ) internal {
        // Fetch actual current totalSupply - it's already updated by the time handleAction is called
        uint256 actualTotalSupply = IScaledBalanceToken(asset)
            .scaledTotalSupply();

        // FIX Issue #28: Pass epoch end timestamp so the controller clamps
        // the index calculation to the epoch boundary
        uint256 previousEpochEnd = EpochConfig.end(currentEpoch - 1);

        uint256 index = REWARDS.updateRewardIndexForTracker(
            asset,
            reward,
            actualTotalSupply,
            previousEpochEnd
        );

        // Only snapshot the most recent completed epoch
        uint256 targetEpoch = currentEpoch - 1;
        epochIndexSnapshot[asset][reward][targetEpoch] = index;
        emit EpochIndexSnapshot(asset, reward, targetEpoch, index);

        lastSnapshotEpoch[asset][reward] = targetEpoch;
    }

    /// @notice Finalize rewards when user exits eligible status
    function _finalizeUserRewards(
        address user,
        address asset,
        uint64 eligibleSince,
        bool isSupplier,
        uint256 totalSupply,
        uint256 currentEpoch
    ) internal {
        // Build context struct
        ProcessContext memory ctx;
        ctx.user = user;
        ctx.asset = asset;
        ctx.eligibleSince = eligibleSince;
        ctx.currentEpoch = currentEpoch;
        ctx.totalSupply = totalSupply;
        ctx.userBalance = IScaledBalanceToken(asset).scaledBalanceOf(user);
        ctx.assetUnit = 10 ** REWARDS.getAssetDecimals(asset);
        ctx.eligibleEpoch = _epochAtTimestamp(eligibleSince);

        ctx.threshold = isSupplier
            ? STRATEGY.supplierUptimeThresholdBps()
            : STRATEGY.borrowerUptimeThresholdBps();

        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);

        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(asset, r);
            _finalizeRewardForUser(ctx, reward);
        }
    }

    /// @notice Finalize a single reward for user using context struct
    /// @dev Uses snapshot-based processing similar to _processEpochsForReward
    function _finalizeRewardForUser(
        ProcessContext memory ctx,
        address reward
    ) internal {
        UserRewards storage ur = _userRewards[ctx.user][ctx.asset][reward];

        // Ensure snapshots are up to date
        uint256 lastSnapshot = lastSnapshotEpoch[ctx.asset][reward];
        if (ctx.currentEpoch > 0 && lastSnapshot < ctx.currentEpoch - 1) {
            _snapshotEpoch(
                ctx.asset,
                reward,
                ctx.totalSupply,
                ctx.currentEpoch
            );
        }

        uint256 processedEpoch = ur.lastClaimedEpoch > ctx.eligibleEpoch
            ? ur.lastClaimedEpoch
            : ctx.eligibleEpoch;
        uint256 startIndex = ur.userIndex;

        // Process each snapshot found in the range
        while (processedEpoch < ctx.currentEpoch) {
            uint256 snapshotEpoch = _findNextSnapshot(
                ctx.asset,
                reward,
                processedEpoch,
                ctx.currentEpoch
            );
            if (snapshotEpoch == type(uint256).max) break;

            uint256 endIndex = epochIndexSnapshot[ctx.asset][reward][
                snapshotEpoch
            ];
            if (endIndex > startIndex) {
                uint256 epochRewards = (ctx.userBalance *
                    (endIndex - startIndex)) / ctx.assetUnit;
                // Check eligibility for the snapshot epoch using the finalization context
                bool eligible = _checkEpochEligibility(
                    ctx.eligibleSince,
                    snapshotEpoch,
                    ctx.threshold
                );
                _distributeEpochRewards(
                    ctx.user,
                    ctx.asset,
                    reward,
                    snapshotEpoch,
                    epochRewards,
                    eligible
                );
                startIndex = endIndex;
            }

            processedEpoch = snapshotEpoch + 1;
        }

        ur.userIndex = uint128(REWARDS.getRewardIndex(ctx.asset, reward));
        ur.lastClaimedEpoch = uint64(ctx.currentEpoch);
    }

    /// @notice Check if user is eligible for epoch (supplier OR borrower)
    function _isUserEligibleForEpoch(
        ProcessContext memory ctx,
        uint256 epochId
    ) internal view returns (bool) {
        if (
            ctx.supplierSince != 0 &&
            _checkEpochEligibility(
                ctx.supplierSince,
                epochId,
                ctx.supplierThreshold
            )
        ) {
            return true;
        }
        if (
            ctx.borrowerSince != 0 &&
            _checkEpochEligibility(
                ctx.borrowerSince,
                epochId,
                ctx.borrowerThreshold
            )
        ) {
            return true;
        }
        return false;
    }

    /// @notice Distribute epoch rewards to accrued or undistributed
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
            REWARDS.recordUndistributed(epochId, reward, epochRewards);
        }
        emit EpochClosed(user, asset, reward, epochId, epochRewards, eligible);
    }

    /// @notice Check if user was eligible for an epoch based on uptime threshold
    function _checkEpochEligibility(
        uint64 eligibleSince,
        uint256 epochId,
        uint16 thresholdBps
    ) internal view returns (bool) {
        if (eligibleSince == 0) return false;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);

        // If became eligible after epoch ended - not eligible
        if (eligibleSince >= epochEnd) return false;

        // Calculate effective time range
        uint256 effectiveStart = eligibleSince > epochStart
            ? eligibleSince
            : epochStart;
        uint256 effectiveEnd = block.timestamp < epochEnd
            ? block.timestamp
            : epochEnd;

        if (effectiveStart >= effectiveEnd) return false;

        uint256 eligibleTime = effectiveEnd - effectiveStart;

        // uptime >= threshold?
        return (eligibleTime * 10000) / EpochConfig.DURATION >= thresholdBps;
    }

    /// @notice Get epoch ID for a given timestamp
    function _epochAtTimestamp(
        uint64 timestamp
    ) internal view returns (uint256) {
        if (timestamp < START_TIMESTAMP) return 0;
        return (timestamp - START_TIMESTAMP) / DURATION;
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
        if (
            block.timestamp >=
            uint256(lastCp.timestamp) + TVL_CHECKPOINT_INTERVAL ||
            lastCp.timestamp == 0
        ) {
            tvlCheckpointIndex = (tvlCheckpointIndex + 1) % 8;
            tvlCheckpoints[tvlCheckpointIndex] = TvlCheckpoint({
                timestamp: uint64(block.timestamp),
                cumulative: uint192(tvlCumulative)
            });
        }
    }

    /// @notice Find the checkpoint closest to (but before) a target timestamp
    /// @param targetTime The timestamp to find a checkpoint before
    /// @return timestamp The checkpoint timestamp (0 if not found)
    /// @return cumulative The cumulative value at that checkpoint
    function _findCheckpointBefore(
        uint256 targetTime
    ) internal view returns (uint256 timestamp, uint256 cumulative) {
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
        (uint256 pastTime, uint256 pastCumulative) = _findCheckpointBefore(
            targetTime
        );

        // Need at least one historical checkpoint
        if (pastTime == 0) return 0;

        // Calculate current cumulative, but ignore data from last MIN_STALENESS
        // This protects against flash loan manipulation
        uint256 safeTime = block.timestamp > MIN_STALENESS
            ? block.timestamp - MIN_STALENESS
            : 0;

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
        (uint256 pastTime, ) = _findCheckpointBefore(targetTime);
        return pastTime > 0;
    }
}
