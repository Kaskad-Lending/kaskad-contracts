// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IKaskadActivityTracker {
    /// @notice User rewards tracking state
    struct UserRewards {
        uint64 lastClaimedEpoch;  // Last closed/claimed epoch
        uint128 userIndex;         // User's index at last claim
        bool initialized;          // Whether user has been initialized for this asset/reward
    }

    event EpochClosed(
        address indexed user,
        address indexed asset,
        address indexed reward,
        uint256 epochId,
        uint256 rewards,
        bool eligible
    );

    event EpochIndexSnapshot(
        address indexed asset,
        address indexed reward,
        uint256 indexed epochId,
        uint256 index
    );

    event EligibilityFinalized(
        address indexed user,
        address indexed asset,
        uint64 eligibleSince,
        bool isSupplier
    );

    error ZeroAddress();

    function closeUserEpochs(address[] calldata assets, address user) external;

    function handleAction(address asset, address user, uint256 totalSupply, uint256 userBalance) external;

    /// @notice Get epoch index snapshot for lazy calculation
    function epochIndexSnapshot(address asset, address reward, uint256 epochId) external view returns (uint256);
}
