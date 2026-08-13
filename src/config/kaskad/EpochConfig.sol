// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

abstract contract EpochConfig {
    uint256 public immutable DURATION;
    uint256 public immutable START_TIMESTAMP;

    uint256 constant MAX_DEPLOYMENT_BUFFER = 24 hours;

    error EpochStartTooFarInFuture();
    error EpochDurationOutOfBounds();

    constructor(uint256 startTimestamp, uint256 epochDuration) {
        if (startTimestamp > block.timestamp && startTimestamp - block.timestamp > MAX_DEPLOYMENT_BUFFER) {
            revert EpochStartTooFarInFuture();
        }
        if (epochDuration < 1 days || epochDuration > 365 days) {
            revert EpochDurationOutOfBounds();
        }
        START_TIMESTAMP = startTimestamp;
        DURATION = epochDuration;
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
