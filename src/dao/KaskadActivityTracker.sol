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

    error OnlyRewardsController();

    modifier onlyRewardsController() {
        if (msg.sender != address(REWARDS)) revert OnlyRewardsController();
        _;
    }

    constructor(IKaskadStrategy strategy_, KaskadRewardsController rewards_) {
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

        // 1. Snapshot previous epoch indices if needed
        _maybeSnapshotPreviousEpoch(asset, currentEpoch, totalSupply);

        // 2. Get eligibility BEFORE sync
        uint64 oldSupplierSince = STRATEGY.getSupplierEligibleSince(user);
        uint64 oldBorrowerSince = STRATEGY.getBorrowerEligibleSince(user);

        // 3. Sync participation (updates eligibleSince in Strategy)
        STRATEGY.syncParticipation(user);

        // 4. Get eligibility AFTER sync and check for exits
        uint64 newSupplierSince = STRATEGY.getSupplierEligibleSince(user);
        uint64 newBorrowerSince = STRATEGY.getBorrowerEligibleSince(user);

        // 5. If user EXITED supplier eligible status - finalize rewards for ALL assets
        if (oldSupplierSince != 0 && newSupplierSince == 0) {
            _finalizeAllAssetsForUser(
                user,
                oldSupplierSince,
                true,
                currentEpoch
            );
        }
        // 6. If user EXITED borrower eligible status - finalize rewards for ALL assets
        if (oldBorrowerSince != 0 && newBorrowerSince == 0) {
            _finalizeAllAssetsForUser(
                user,
                oldBorrowerSince,
                false,
                currentEpoch
            );
        }

        // 7. Initialize user index if needed
        _initializeUserIndexIfNeeded(user, asset, currentEpoch);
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

            if (ur.userIndex == 0) {
                ur.userIndex = uint128(REWARDS.getRewardIndex(asset, reward));
                ur.lastClaimedEpoch = uint64(currentEpoch);
            }
        }
    }

    /// @notice Close user epochs and claim rewards - called before claim
    function closeUserEpochs(address[] calldata assets, address user) external {
        ProcessContext memory ctx;
        ctx.user = user;
        ctx.currentEpoch = current();
        ctx.supplierSince = STRATEGY.getSupplierEligibleSince(user);
        ctx.borrowerSince = STRATEGY.getBorrowerEligibleSince(user);
        (ctx.supplierThreshold, ctx.borrowerThreshold) = STRATEGY
            .getUptimeThresholds();

        for (uint256 i = 0; i < assets.length; ++i) {
            ctx.asset = assets[i];
            ctx.totalSupply = IScaledBalanceToken(ctx.asset)
                .scaledTotalSupply();
            ctx.userBalance = IScaledBalanceToken(ctx.asset).scaledBalanceOf(
                user
            );
            ctx.assetUnit = 10 ** REWARDS.getAssetDecimals(ctx.asset);

            // Snapshot if needed
            _maybeSnapshotPreviousEpoch(
                ctx.asset,
                ctx.currentEpoch,
                ctx.totalSupply
            );

            _processAssetRewards(ctx);
        }
    }

    /// @notice Process all rewards for an asset
    function _processAssetRewards(ProcessContext memory ctx) internal {
        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(ctx.asset);
        if (numRewards == 0) return;

        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(ctx.asset, r);
            UserRewards storage ur = _userRewards[ctx.user][ctx.asset][reward];

            // Skip if never initialized or already processed
            if (ur.userIndex == 0 || ur.lastClaimedEpoch >= ctx.currentEpoch)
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
                lastSnapshot < currentEpoch - 1 ||
                (lastSnapshot == 0 && currentEpoch > 0)
            ) {
                _snapshotEpoch(asset, reward, totalSupply, currentEpoch);
            }
        }
    }

    /// @notice Record snapshot for the most recent completed epoch
    /// @dev Only snapshots the last epoch, not all missed epochs.
    ///      Rewards accumulated during skipped epochs are attributed to this snapshot epoch.
    ///      This ensures eligibility is checked at the time rewards are realized.
    function _snapshotEpoch(
        address asset,
        address reward,
        uint256 totalSupply,
        uint256 currentEpoch
    ) internal {
        uint256 index = REWARDS.updateRewardIndexForTracker(
            asset,
            reward,
            totalSupply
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

        (uint16 supplierThreshold, uint16 borrowerThreshold) = STRATEGY
            .getUptimeThresholds();
        ctx.threshold = isSupplier ? supplierThreshold : borrowerThreshold;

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
        if (lastSnapshot < ctx.currentEpoch - 1 && ctx.currentEpoch > 0) {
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
}
