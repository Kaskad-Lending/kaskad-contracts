// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {KaskadActivityTracker} from "../dao/KaskadActivityTracker.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";
import {KaskadRewardsController} from "../KaskadRewardsController.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

/// @title MigratableKaskadActivityTracker
/// @notice Extends KaskadActivityTracker with admin-only migration functions to
///         force-initialize user reward tracking state and epoch index snapshots.
///         After completeMigration(), behaves identically to KaskadActivityTracker.
///
/// @dev Why this is needed:
///   - `_userRewards[user][asset][reward].initialized` must be `true` with
///     `lastClaimedEpoch = 0` so users can claim rewards from epoch 0.
///     Without this, `_initializeUserIndexIfNeeded` would set
///     `lastClaimedEpoch = currentEpoch` on first interaction, skipping past epochs.
///   - `epochIndexSnapshot` may need to be force-set for completed epochs
///     if the natural snapshot mechanism hasn't run (e.g., no one called
///     handleAction in the first epoch after deployment).
contract MigratableKaskadActivityTracker is
    KaskadActivityTracker,
    AccessControl
{
    bool public migrationComplete;

    event MigrationCompleted();
    event UserRewardsForced(
        address indexed user,
        address indexed asset,
        address indexed reward
    );
    event EpochSnapshotForced(
        address indexed asset,
        address indexed reward,
        uint256 epochId,
        uint256 index
    );

    error MigrationAlreadyComplete();
    error ArrayLengthMismatch();

    modifier onlyDuringMigration() {
        if (migrationComplete) revert MigrationAlreadyComplete();
        _;
    }

    constructor(
        IKaskadStrategy strategy_,
        KaskadRewardsController rewards_,
        uint256 epochStartTimestamp,
        address admin_
    ) KaskadActivityTracker(strategy_, rewards_, epochStartTimestamp) {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
    }

    /// @notice Force-initialize user reward tracking for specific asset/reward pairs
    /// @dev Sets initialized=true, userIndex=0, lastClaimedEpoch=0 so the user
    ///      can claim rewards starting from epoch 0.
    /// @param users Array of user addresses
    /// @param assets Array of asset addresses (aTokens/vTokens) — same for all users
    /// @param reward The reward token address
    function forceInitUserRewards(
        address[] calldata users,
        address[] calldata assets,
        address reward
    ) external onlyRole(DEFAULT_ADMIN_ROLE) onlyDuringMigration {
        for (uint256 i = 0; i < users.length; i++) {
            for (uint256 j = 0; j < assets.length; j++) {
                UserRewards storage ur = _userRewards[users[i]][assets[j]][
                    reward
                ];
                if (!ur.initialized) {
                    ur.lastClaimedEpoch = 0;
                    ur.userIndex = 0;
                    ur.initialized = true;
                    emit UserRewardsForced(users[i], assets[j], reward);
                }
            }
        }
    }

    /// @notice Force-set an epoch index snapshot for a given asset/reward/epoch
    /// @dev Used when we need to represent historical epoch rewards that the natural
    ///      snapshot mechanism hasn't captured (e.g., epochs that completed before
    ///      the new contracts were deployed). The index value should be:
    ///        emissionPerSecond × DURATION × 10^decimals / scaledTotalSupply
    ///      for the first epoch, and cumulative for subsequent epochs.
    /// @param asset The asset address
    /// @param reward The reward token address
    /// @param epochId The epoch to snapshot
    /// @param index The cumulative reward index value at epoch end
    function forceSetEpochSnapshot(
        address asset,
        address reward,
        uint256 epochId,
        uint256 index
    ) external onlyRole(DEFAULT_ADMIN_ROLE) onlyDuringMigration {
        epochIndexSnapshot[asset][reward][epochId] = index;
        _setEpochStartIndexCache(asset, reward, epochId + 1, index);

        uint256 sentinel = epochId + 1;
        if (sentinel > lastSnapshotEpoch[asset][reward]) {
            lastSnapshotEpoch[asset][reward] = sentinel;
        }

        emit EpochSnapshotForced(asset, reward, epochId, index);
    }

    /// @notice Batch force-set epoch snapshots for multiple assets
    /// @param assets Array of asset addresses
    /// @param reward The reward token address
    /// @param epochId The epoch to snapshot
    /// @param indices Array of index values (one per asset)
    function batchForceSetEpochSnapshot(
        address[] calldata assets,
        address reward,
        uint256 epochId,
        uint256[] calldata indices
    ) external onlyRole(DEFAULT_ADMIN_ROLE) onlyDuringMigration {
        if (assets.length != indices.length) revert ArrayLengthMismatch();

        for (uint256 i = 0; i < assets.length; i++) {
            epochIndexSnapshot[assets[i]][reward][epochId] = indices[i];
            _setEpochStartIndexCache(assets[i], reward, epochId + 1, indices[i]);

            uint256 sentinel = epochId + 1;
            if (sentinel > lastSnapshotEpoch[assets[i]][reward]) {
                lastSnapshotEpoch[assets[i]][reward] = sentinel;
            }

            emit EpochSnapshotForced(assets[i], reward, epochId, indices[i]);
        }
    }

    /// @notice Seal migration — no more forced state changes
    function completeMigration()
        external
        onlyRole(DEFAULT_ADMIN_ROLE)
        onlyDuringMigration
    {
        migrationComplete = true;
        emit MigrationCompleted();
    }
}
