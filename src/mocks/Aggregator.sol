// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {IAggregator} from "./IAggregator.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

contract Aggregator is IAggregator, Ownable {
    event PriceUpdate(uint indexed current, uint128 updatedAt);

    Round internal _round;

    struct Round {
        int256 answer;
        uint8 decimal;
        string description;
        uint256 startedAt;
        uint256 updatedAt;
        uint80 roundId;
    }

    constructor(uint _initialAnswer) Ownable(msg.sender) {
        _round = Round({
            answer: int(_initialAnswer),
            decimal: 8,
            description: "",
            startedAt: block.timestamp,
            updatedAt: block.timestamp,
            roundId: uint80(block.number)
        });

        emit PriceUpdate(_initialAnswer, uint128(block.timestamp));
    }

    function setLatestAnswer(uint _answer) external onlyOwner {
        _round.answer = int(_answer);
        _round.updatedAt = block.timestamp;
        _round.roundId = uint80(block.number);
        emit PriceUpdate(_answer, uint128(block.timestamp));
    }

    function decimals() external view returns (uint8) {
        return _round.decimal;
    }

    function description() external view returns (string memory) {
        return _round.description;
    }

    function latestAnswer() external view returns (int256) {
        return _round.answer;
    }

    function getRoundData(
        uint80 _roundId
    )
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        )
    {
        return (
            _roundId,
            _round.answer,
            _round.startedAt,
            _round.updatedAt,
            _roundId
        );
    }

    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        )
    {
        return (
            _round.roundId,
            _round.answer,
            _round.startedAt,
            _round.updatedAt,
            _round.roundId
        );
    }

    function latestTimestamp() external view returns (uint256) {
        return _round.updatedAt;
    }

    function latestRound() external view returns (uint256) {
        return _round.roundId;
    }

    function getAnswer(uint256) external view returns (int256) {
        return _round.answer;
    }

    function getTimestamp(uint256) external view returns (uint256) {
        return _round.updatedAt;
    }
}
