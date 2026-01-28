// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {
    ReentrancyGuard
} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";
import {DecisionParams} from "../utils/DecisionParams.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";
// Note: KaskadGovernor inherits from DecisionParams which inherits EpochConfig indirectly
// We use the inherited current() and end() functions
import {IKaskadGovernor} from "../interfaces/IKaskadGovernor.sol";
import {IEmissionManager} from "../interfaces/IEmissionManager.sol";

contract KaskadGovernor is
    ReentrancyGuard,
    AccessControl,
    DecisionParams,
    EpochConfig,
    IKaskadGovernor
{
    uint256 constant VOTING_WINDOW = 7 days;
    IKaskadStrategy public immutable strategy;
    
    // Epoch hook targets (set via admin)
    address public emissionManager;

    mapping(uint256 => mapping(Decision => uint256)) private sumWeights;
    mapping(uint256 => mapping(Decision => uint256)) private sumWeightedValues;
    mapping(uint256 => mapping(Decision => uint16)) private finalizedValues;

    mapping(uint256 => mapping(address => mapping(Decision => bool)))
        public hasVoted;

    mapping(uint256 => bool) public epochFinalized;

    mapping(Decision => GovernorDecisionParams) private _decisionParams;

    constructor(IKaskadStrategy strategy_, address admin_) DecisionParams() {
        if (address(strategy_) == address(0)) {
            revert StrategyZeroAddress();
        }

        if (admin_ == address(0)) {
            revert AdminZeroAddress();
        }

        strategy = strategy_;

        _grantRole(DEFAULT_ADMIN_ROLE, admin_);

        // Initialize decision parameters from DecisionParams ranges
        _initDecisionParams();
    }

    function _initDecisionParams() internal {
        for (uint8 i = 1; i <= 10; ++i) {
            Decision d = Decision(i);
            uint32 range = decisionRanges[i];
            uint16 minBps = uint16(range & 0xFFFF);
            uint16 maxBps = uint16(range >> 16);
            _decisionParams[d] = GovernorDecisionParams({
                minBps: minBps,
                maxBps: maxBps
            });
        }
    }

    function currentEpoch() public view returns (uint256) {
        return current();
    }

    function vote(Decision decision, uint16 valueBps) external nonReentrant {
        if (decision == Decision.RESERVED) {
            revert InvalidDecision();
        }

        uint256 current = currentEpoch();
        if (current == 0) revert NoPastEpoch();

        uint256 epoch = current - 1;

        if (epochFinalized[epoch]) {
            revert EpochAlreadyFinalized();
        }

        uint256 epochEnd = end(epoch);

        if (block.timestamp < epochEnd) {
            revert VotingWindowNotStarted();
        }

        if (block.timestamp > epochEnd + VOTING_WINDOW) {
            revert VotingWindowClosed();
        }

        GovernorDecisionParams storage p = _decisionParams[decision];
        if (valueBps < p.minBps || valueBps > p.maxBps) {
            revert ValueOutOfBounds();
        }

        if (hasVoted[epoch][msg.sender][decision]) {
            revert AlreadyVoted();
        }

        uint256 weight = strategy.votingWeight(msg.sender);

        if (weight == 0) {
            revert ZeroWeight();
        }

        hasVoted[epoch][msg.sender][decision] = true;
        sumWeights[epoch][decision] += weight;
        sumWeightedValues[epoch][decision] += weight * valueBps;
        strategy.notifyVote(msg.sender);

        emit Voted(epoch, decision, msg.sender, valueBps, weight);
    }

    function finalizeEpoch(
        uint256 epoch
    ) external nonReentrant returns (uint16[10] memory results) {
        if (epoch >= currentEpoch()) {
            revert EpochTooEarly();
        }

        if (epochFinalized[epoch]) {
            revert EpochAlreadyFinalized();
        }

        uint256 epochEnd = end(epoch);

        if (block.timestamp <= epochEnd + VOTING_WINDOW) {
            revert VotingWindowActive();
        }

        for (uint8 i = 1; i <= 10; ++i) {
            Decision d = Decision(i);

            GovernorDecisionParams memory p = _decisionParams[d];

            uint256 totalWeight = sumWeights[epoch][d];

            uint16 value = p.minBps;

            if (totalWeight > 0) {
                value = uint16(sumWeightedValues[epoch][d] / totalWeight);
            }

            finalizedValues[epoch][d] = value;

            results[i - 1] = value;

            try strategy.applyDecision(d, value) {} catch {
                revert DecisionExecutionFailed(d);
            }
        }

        epochFinalized[epoch] = true;

        emit EpochFinalized(epoch, results);
        
        // Execute epoch hooks (safe, uses try/catch to never block finalization)
        _executeEpochHooks(epoch);
    }
    
    /// @notice Execute post-finalization hooks
    /// @dev Uses try/catch to ensure epoch finalization is never blocked
    function _executeEpochHooks(uint256 epoch) internal {
        // 1. Distribute KSKD emission for this epoch
        if (emissionManager != address(0)) {
            try IEmissionManager(emissionManager).maybeDistributeEpoch(epoch) {} catch {}
        }
    }
    
    /// @notice Set emission manager for epoch hooks
    function setEmissionManager(address emissionManager_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        emissionManager = emissionManager_;
        emit EmissionManagerSet(emissionManager_);
    }

    function epochDecision(
        uint256 epoch,
        Decision decision
    ) external view returns (uint16) {
        if (!epochFinalized[epoch]) {
            revert EpochNotFinalized();
        }

        if (decision == Decision.RESERVED) {
            revert InvalidDecision();
        }

        return finalizedValues[epoch][decision];
    }

    function updateBounds(
        Decision decision,
        uint16 minBps,
        uint16 maxBps
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (decision == Decision.RESERVED) revert InvalidDecision();
        if (minBps > maxBps) revert InvalidBounds();

        _decisionParams[decision].minBps = minBps;
        _decisionParams[decision].maxBps = maxBps;

        emit BoundsUpdated(decision, minBps, maxBps);
    }

    function decisionParams(
        Decision decision
    ) external view returns (GovernorDecisionParams memory) {
        return _decisionParams[decision];
    }
}
