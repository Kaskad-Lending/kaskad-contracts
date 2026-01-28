// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {DecisionParams} from "../utils/DecisionParams.sol";

interface IDecisionExecutor {
    function applyDecision(
        DecisionParams.Decision decision,
        uint16 valueBps
    ) external;
}
