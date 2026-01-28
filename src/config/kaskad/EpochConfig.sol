// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

abstract contract EpochConfig {
    uint constant DURATION = 30 days;
    uint immutable START_TIMESTAMP;

    constructor() {
        START_TIMESTAMP = block.timestamp;
        // START_TIMESTAMP = startTimestamp;
    }

    function current() public view returns (uint256) {
        return (block.timestamp - START_TIMESTAMP) / DURATION;
    }

    function start(uint256 epochId) public view returns (uint256) {
        return epochId * DURATION + START_TIMESTAMP;
    }

    function end(uint256 epochId) public view returns (uint256) {
        return (epochId + 1) * DURATION + START_TIMESTAMP;
    }
}
