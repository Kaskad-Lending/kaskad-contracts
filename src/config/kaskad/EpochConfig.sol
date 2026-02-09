// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title EpochConfig
/// @notice Provides epoch timing calculations with synchronized start timestamp
/// @dev All contracts inheriting this MUST pass the same startTimestamp to ensure epoch synchronization
abstract contract EpochConfig {
    uint256 public constant DURATION = 30 days;
    uint256 public immutable START_TIMESTAMP;

    /// @notice Maximum allowed time difference between startTimestamp and block.timestamp
    /// @dev Prevents deployment with timestamps too far in the future
    uint256 constant MAX_DEPLOYMENT_BUFFER = 24 hours;

    error EpochStartTooFarInFuture();

    constructor(uint256 startTimestamp) {
        // startTimestamp can be in the past (already started) or slightly in the future
        // But not too far in the future to prevent misconfiguration
        if (
            startTimestamp > block.timestamp &&
            startTimestamp - block.timestamp > MAX_DEPLOYMENT_BUFFER
        ) {
            revert EpochStartTooFarInFuture();
        }
        START_TIMESTAMP = startTimestamp;
    }

    function current() public view returns (uint256) {
        if (block.timestamp < START_TIMESTAMP) return 0;
        return (block.timestamp - START_TIMESTAMP) / DURATION;
    }

    function start(uint256 epochId) public view returns (uint256) {
        return epochId * DURATION + START_TIMESTAMP;
    }

    function end(uint256 epochId) public view returns (uint256) {
        return (epochId + 1) * DURATION + START_TIMESTAMP;
    }
}
