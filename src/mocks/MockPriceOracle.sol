// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Aggregator} from "./Aggregator.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

contract MockPriceOracle is AccessControl {
    mapping(address => Aggregator) public aggregators;

    event SetPrice(address indexed tokenAddress, uint indexed price);

    bytes32 public constant OPERATOR_ROLE = keccak256("OPERATOR");

    constructor() {
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(OPERATOR_ROLE, msg.sender);
        _setRoleAdmin(OPERATOR_ROLE, DEFAULT_ADMIN_ROLE);
        _setRoleAdmin(DEFAULT_ADMIN_ROLE, DEFAULT_ADMIN_ROLE);
    }

    function setPrice(
        address token,
        uint price
    ) external onlyRole(OPERATOR_ROLE) {
        emit SetPrice(token, price);

        Aggregator aggregator = aggregators[token];

        if (address(aggregator) == address(0)) {
            aggregator = new Aggregator(price);
            aggregators[token] = aggregator;
            return;
        }

        aggregator.setLatestAnswer(price);
    }

    function removeAggregator(
        address token
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        delete aggregators[token];
    }
}
