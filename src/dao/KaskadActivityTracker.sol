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

    /// @notice Cached epoch-start index for first user initialization
    /// @dev Stores index + 1 so zero remains the uninitialized sentinel.
    mapping(address => mapping(address => mapping(uint256 => uint256)))
        internal _epochStartIndexCache;

    /// @notice User rewards tracking
    /// user => asset => reward => UserRewards
    mapping(address => mapping(address => mapping(address => UserRewards)))
        public _userRewards;

    // ============ TWAB (Time-Weighted Average Balance) State ============
    // FIX for Issue #39: fair reward calculation using average balance per epoch

    /// @notice Running cumulative of balance × time (seconds) for each user/asset
    mapping(address => mapping(address => uint256))
        public userBalTimeCumulative;

    /// @notice Timestamp of last TWAB update for each user/asset
    mapping(address => mapping(address => uint256)) public userTwabLastUpdate;

    /// @notice Cumulative value at each epoch start boundary
    /// user => asset => epochId => cumulative
    mapping(address => mapping(address => mapping(uint256 => uint256)))
        public userEpochStartCumulative;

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
    mapping(address => mapping(uint256 => uint256))
        public totalSupplyEpochStartCumulative;

    /// @notice Last epoch for which totalSupply epoch start cumulative was recorded
    mapping(address => uint256) public totalSupplyTwabLastEpoch;

    /// @dev Internal struct to pass processing context
    struct ProcessContext {
        address user;
        address asset;
        uint64 eligibleSince;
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
        uint256 userBalance
    ) external onlyRewardsController {
        uint256 currentEpoch = current();

        // 0. Update TWAP TVL accumulator (uses previous TVL, flash-loan resistant)
        _updateTvlAccumulator();

        // 1. Snapshot previous epoch indices if needed.
        //    This also seeds the epoch-start cache used for first initialization.
        _maybeSnapshotPreviousEpoch(asset, currentEpoch, totalSupply);

        // 2. Initialize new users from the cached epoch boundary index, not live storage.
        _initializeUserIndexIfNeeded(user, asset, currentEpoch);

        // 2.5 Update TWAB accumulators (must be BEFORE _closeForAsset)
        _updateUserTwab(user, asset, currentEpoch, userBalance);
        _updateTotalSupplyTwab(asset, currentEpoch, totalSupply);

        // 2.6 Seal past epochs using TWAB-based reward calculation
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
    /// @dev Uses the cached epoch-start index so TWAB remains the only time-weighting factor.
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
                ur.userIndex = uint128(
                    _getEpochStartIndexForInitialization(
                        asset,
                        reward,
                        currentEpoch
                    )
                );
                ur.lastClaimedEpoch = uint64(currentEpoch);
                ur.initialized = true;
            }
        }
    }

    /// @notice Close user epochs and claim rewards - called before claim
    function closeUserEpochs(address[] calldata assets, address user) external {
        uint256 currentEpoch = current();
        for (uint256 i = 0; i < assets.length; ++i) {
            _updateUserTwab(user, assets[i], currentEpoch);
            _updateTotalSupplyTwab(assets[i], currentEpoch);
            _closeForAsset(user, assets[i], currentEpoch);
        }
    }

    /// @notice Close past epochs for a single asset using TWAB
    /// @dev FIX for Issue #39: uses time-weighted average balance per epoch
    ///      instead of point-in-time balance to prevent reward inflation.
    function _closeForAsset(
        address user,
        address asset,
        uint256 currentEpoch
    ) internal {
        uint256 totalSupply = IScaledBalanceToken(asset).scaledTotalSupply();
        uint256 assetUnit = 10 ** REWARDS.getAssetDecimals(asset);

        _maybeSnapshotPreviousEpoch(asset, currentEpoch, totalSupply);

        ProcessContext memory ctx;
        ctx.user = user;
        ctx.asset = asset;
        ctx.currentEpoch = currentEpoch;
        ctx.totalSupply = totalSupply;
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
                uint256 twab = _getUserTwabForEpoch(
                    ctx.user,
                    ctx.asset,
                    snapshotEpoch
                );
                uint256 epochRewards = (twab * (endIndex - startIndex)) /
                    ctx.assetUnit;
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
            // lastSnapshotEpoch stores (epoch + 1), so 0 = uninitialized
            uint256 stored = lastSnapshotEpoch[asset][reward];
            uint256 previousEpoch = currentEpoch - 1;

            // Need to snapshot if never snapshotted OR last snapshot is before previous epoch
            if (stored == 0 || (stored - 1) < previousEpoch) {
                _snapshotEpoch(asset, reward, totalSupply, currentEpoch);
            }
        }
    }

    /// @notice Record snapshots for ALL missed epochs (FIX for Issue #40)
    /// @dev FIX Issue #41: passes epochEndTimestamp to clamp index at epoch boundary
    ///      lastSnapshotEpoch stores (epoch + 1) to disambiguate 0 = uninitialized vs epoch 0
    function _snapshotEpoch(
        address asset,
        address reward,
        uint256,
        /* totalSupply - ignored, we fetch current value */
        uint256 currentEpoch
    ) internal {
        // FIX Issue #39: use TWAB totalSupply as index divisor
        // This ensures Σ(TWAB_user_i) = TWAB_totalSupply, so 100% of rewards are distributed.
        uint256 targetEpoch = currentEpoch - 1;
        uint256 actualTotalSupply = _getTotalSupplyTwabForEpoch(
            asset,
            targetEpoch
        );
        // Fallback to point-in-time if TWAB not yet initialized
        if (actualTotalSupply == 0) {
            actualTotalSupply = IScaledBalanceToken(asset).scaledTotalSupply();
        }

        // FIX Issue #41: Pass epoch end timestamp so the controller clamps
        // the index calculation to the epoch boundary
        uint256 previousEpochEnd = EpochConfig.end(currentEpoch - 1);

        uint256 index = REWARDS.updateRewardIndexForTracker(
            asset,
            reward,
            actualTotalSupply,
            previousEpochEnd // ← epoch-boundary clamping
        );

        // FIX Issue #40: Snapshot ALL missed epochs
        // lastSnapshotEpoch stores (epoch + 1), so 0 = uninitialized
        uint256 stored = lastSnapshotEpoch[asset][reward];
        uint256 startEpoch = (stored == 0) ? 0 : stored; // stored = lastEpoch + 1, so stored IS the next epoch
        uint256 endEpoch = currentEpoch - 1;

        for (uint256 e = startEpoch; e <= endEpoch; e++) {
            epochIndexSnapshot[asset][reward][e] = index;
            emit EpochIndexSnapshot(asset, reward, e, index);
            _setEpochStartIndexCache(asset, reward, e + 1, index);
        }

        // Store (endEpoch + 1) so 0 remains the uninitialized sentinel
        lastSnapshotEpoch[asset][reward] = endEpoch + 1;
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

        // lastSnapshotEpoch stores (epoch + 1), so 0 = uninitialized
        uint256 stored = lastSnapshotEpoch[ctx.asset][reward];
        if (
            ctx.currentEpoch > 0 &&
            (stored == 0 || (stored - 1) < ctx.currentEpoch - 1)
        ) {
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
                uint256 twab = _getUserTwabForEpoch(
                    ctx.user,
                    ctx.asset,
                    snapshotEpoch
                );
                uint256 epochRewards = (twab * (endIndex - startIndex)) /
                    ctx.assetUnit;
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

    function _getEpochStartIndexForInitialization(
        address asset,
        address reward,
        uint256 epochId
    ) internal returns (uint256) {
        uint256 cached = _epochStartIndexCache[asset][reward][epochId];
        if (cached != 0) {
            return cached - 1;
        }

        if (epochId > 0) {
            uint256 previousEpochIndex = epochIndexSnapshot[asset][reward][
                epochId - 1
            ];
            if (previousEpochIndex != 0) {
                _setEpochStartIndexCache(
                    asset,
                    reward,
                    epochId,
                    previousEpochIndex
                );
                return previousEpochIndex;
            }
        }

        uint256 index = REWARDS.getRewardIndex(asset, reward);
        _setEpochStartIndexCache(asset, reward, epochId, index);
        return index;
    }

    function _setEpochStartIndexCache(
        address asset,
        address reward,
        uint256 epochId,
        uint256 index
    ) internal {
        _epochStartIndexCache[asset][reward][epochId] = index + 1;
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

    // ============ TWAB (Time-Weighted Average Balance) Functions ============

    /// @notice Update the TWAB accumulator for a user/asset pair
    /// @dev Called from handleAction (pre-transfer balance) and closeUserEpochs.
    ///      Accumulates balance×time and records epoch boundary snapshots.
    function _updateUserTwab(
        address user,
        address asset,
        uint256 currentEpoch
    ) internal {
        _updateUserTwab(
            user,
            asset,
            currentEpoch,
            IScaledBalanceToken(asset).scaledBalanceOf(user)
        );
    }

    function _updateUserTwab(
        address user,
        address asset,
        uint256 currentEpoch,
        uint256 currentBalance
    ) internal {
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
                userEpochStartCumulative[user][asset][e] =
                    cumBefore +
                    currentBalance *
                    (epochStart - lastUpdate);
            }
            userTwabLastEpoch[user][asset] = currentEpoch;
        }

        userBalTimeCumulative[user][asset] =
            cumBefore +
            currentBalance *
            elapsed;
        userTwabLastUpdate[user][asset] = block.timestamp;
    }

    /// @notice Get time-weighted average balance for a user/asset during a specific epoch
    /// @dev Returns average of (balance × time_held) / epoch_duration.
    ///      Uses stored epoch start cumulatives when available, otherwise interpolates.
    function _getUserTwabForEpoch(
        address user,
        address asset,
        uint256 epochId
    ) internal view returns (uint256) {
        uint256 lastUpdate = userTwabLastUpdate[user][asset];
        if (lastUpdate == 0) return 0; // Never interacted

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        uint256 cumStored = userBalTimeCumulative[user][asset];
        uint256 lastEpoch = userTwabLastEpoch[user][asset];

        // Current balance for interpolation of uncovered periods
        // Between lastUpdate and now, scaledBalanceOf is constant (no handleAction happened)
        uint256 currentBalance = IScaledBalanceToken(asset).scaledBalanceOf(
            user
        );

        // --- Cumulative at epoch start ---
        uint256 cumAtStart;
        if (epochId <= lastEpoch) {
            // Epoch boundary was already crossed — use stored value
            cumAtStart = userEpochStartCumulative[user][asset][epochId];
        } else if (lastUpdate <= epochStart) {
            // Last update was before this epoch — interpolate
            cumAtStart = cumStored + currentBalance * (epochStart - lastUpdate);
        } else {
            // User's first interaction was DURING this epoch
            // Before their first interaction, balance was 0
            cumAtStart = 0;
        }

        // --- Cumulative at epoch end ---
        uint256 cumAtEnd;
        if (epochId + 1 <= lastEpoch) {
            // Next epoch boundary was already crossed — use its start as this epoch's end
            cumAtEnd = userEpochStartCumulative[user][asset][epochId + 1];
        } else if (lastUpdate >= epochEnd) {
            // Last update was after epoch end — backtrack from stored cumulative
            // cumStored was accumulated up to lastUpdate, so:
            // cumAtEnd = cumStored - currentBalance × (lastUpdate - epochEnd)
            cumAtEnd = cumStored - currentBalance * (lastUpdate - epochEnd);
        } else {
            // Last update was before epoch end — catch up
            cumAtEnd = cumStored + currentBalance * (epochEnd - lastUpdate);
        }

        if (cumAtEnd <= cumAtStart) return 0;
        return (cumAtEnd - cumAtStart) / DURATION;
    }

    /// @notice Update the totalSupply TWAB accumulator for an asset
    function _updateTotalSupplyTwab(
        address asset,
        uint256 currentEpoch
    ) internal {
        _updateTotalSupplyTwab(
            asset,
            currentEpoch,
            IScaledBalanceToken(asset).scaledTotalSupply()
        );
    }

    function _updateTotalSupplyTwab(
        address asset,
        uint256 currentEpoch,
        uint256 currentTotalSupply
    ) internal {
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
                totalSupplyEpochStartCumulative[asset][e] =
                    cumBefore +
                    currentTotalSupply *
                    (epochStart - lastUpdate);
            }
            totalSupplyTwabLastEpoch[asset] = currentEpoch;
        }

        totalSupplyTimeCumulative[asset] =
            cumBefore +
            currentTotalSupply *
            elapsed;
        totalSupplyTwabLastUpdate[asset] = block.timestamp;
    }

    /// @notice Get time-weighted average totalSupply for an asset during a specific epoch
    function _getTotalSupplyTwabForEpoch(
        address asset,
        uint256 epochId
    ) internal view returns (uint256) {
        uint256 lastUpdate = totalSupplyTwabLastUpdate[asset];
        if (lastUpdate == 0) return 0;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        uint256 cumStored = totalSupplyTimeCumulative[asset];
        uint256 lastEpoch = totalSupplyTwabLastEpoch[asset];
        uint256 currentTotalSupply = IScaledBalanceToken(asset)
            .scaledTotalSupply();

        uint256 cumAtStart;
        if (epochId <= lastEpoch) {
            cumAtStart = totalSupplyEpochStartCumulative[asset][epochId];
        } else if (lastUpdate <= epochStart) {
            cumAtStart =
                cumStored +
                currentTotalSupply *
                (epochStart - lastUpdate);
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
