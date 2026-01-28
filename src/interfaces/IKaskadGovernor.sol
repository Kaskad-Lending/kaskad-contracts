// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {DecisionParams} from "../utils/DecisionParams.sol";

interface IKaskadGovernor {
    error StrategyZeroAddress();
    error EpochAlreadyFinalized();
    error VotingWindowNotStarted();
    error VotingWindowClosed();
    error VotingWindowActive();
    error NoPastEpoch();
    error ValueOutOfBounds();
    error AlreadyVoted();
    error ZeroWeight();
    error EpochTooEarly();
    error EpochNotFinalized();
    error InvalidBounds();
    error InvalidDecision();
    error InvalidDecisionHandler();
    error ParamStoreZeroAddress();
    error AdminZeroAddress();
    error DecisionExecutionFailed(DecisionParams.Decision decision);

    event Voted(
        uint256 indexed epoch,
        DecisionParams.Decision indexed decision,
        address indexed voter,
        uint16 valueBps,
        uint256 weight
    );

    event EpochFinalized(uint256 indexed epoch, uint16[10] decisions);

    event EmissionManagerSet(address indexed emissionManager);

    event BoundsUpdated(
        DecisionParams.Decision indexed decision,
        uint16 minBps,
        uint16 maxBps
    );

    struct GovernorDecisionParams {
        uint16 minBps;
        uint16 maxBps;
    }

    function currentEpoch() external view returns (uint256);

    function vote(DecisionParams.Decision decision, uint16 valueBps) external;

    function finalizeEpoch(
        uint256 epoch
    ) external returns (uint16[10] memory results);

    function epochDecision(
        uint256 epoch,
        DecisionParams.Decision decision
    ) external view returns (uint16);

    function updateBounds(
        DecisionParams.Decision decision,
        uint16 minBps,
        uint16 maxBps
    ) external;

    function decisionParams(
        DecisionParams.Decision decision
    ) external view returns (GovernorDecisionParams memory);
}
