// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";
import {DecisionParams} from "../utils/DecisionParams.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";

contract KaskadGovernor is ReentrancyGuard, Ownable2Step, DecisionParams, EpochConfig {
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
    error MustFinalizePrevious();
    error EpochNotFinalized();
    error InvalidBounds();
    error InvalidDecision();
    error InvalidDecisionHandler();
    error ParamStoreZeroAddress();

    event Voted(
        uint256 indexed epoch,
        DecisionParams.Decision indexed decision,
        address indexed voter,
        uint16 valueBps,
        uint256 weight
    );
    event EpochFinalized(uint256 indexed epoch, uint16[10] decisions);

    struct GovernorDecisionParams {
        uint16 minBps;
        uint16 maxBps;
    }
    uint256 public immutable VOTING_WINDOW;
    IKaskadStrategy public immutable strategy;

    mapping(uint256 => mapping(Decision => uint256)) private sumWeights;
    mapping(uint256 => mapping(Decision => uint256)) private sumWeightedValues;
    mapping(uint256 => mapping(Decision => uint16)) private finalizedValues;

    mapping(uint256 => mapping(address => mapping(Decision => bool))) public hasVoted;

    mapping(uint256 => bool) public epochFinalized;

    mapping(Decision => GovernorDecisionParams) private _decisionParams;

    constructor(IKaskadStrategy strategy_, address admin_, uint256 epochStartTimestamp, uint256 epochDuration)
        Ownable(admin_)
        DecisionParams()
        EpochConfig(epochStartTimestamp, epochDuration)
    {
        if (address(strategy_) == address(0)) revert StrategyZeroAddress();

        strategy = strategy_;
        VOTING_WINDOW = DURATION / 4;

        _initDecisionParams();
    }

    function _initDecisionParams() internal {
        for (uint8 i = 1; i <= 10; ++i) {
            Decision d = Decision(i);
            uint32 range = decisionRanges[i];
            uint16 minBps = uint16(range & 0xFFFF);
            uint16 maxBps = uint16(range >> 16);
            _decisionParams[d] = GovernorDecisionParams({minBps: minBps, maxBps: maxBps});
        }
    }

    function currentEpoch() public view returns (uint256) {
        return current();
    }

    function vote(Decision decision, uint16 valueBps) external nonReentrant {
        if (decision == Decision.RESERVED || decision > Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS) {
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

        if (block.timestamp >= epochEnd + VOTING_WINDOW) {
            revert VotingWindowClosed();
        }

        GovernorDecisionParams storage p = _decisionParams[decision];
        if (valueBps < p.minBps || valueBps > p.maxBps) {
            revert ValueOutOfBounds();
        }

        if (hasVoted[epoch][msg.sender][decision]) {
            revert AlreadyVoted();
        }

        strategy.syncForVoting(msg.sender);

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

    function finalizeEpoch(uint256 epoch) external nonReentrant returns (uint16[10] memory results) {
        uint256 current = currentEpoch();
        if (epoch >= current) {
            revert EpochTooEarly();
        }

        if (epoch > 0 && !epochFinalized[epoch - 1]) {
            revert MustFinalizePrevious();
        }

        if (epochFinalized[epoch]) {
            revert EpochAlreadyFinalized();
        }

        uint256 epochEnd = end(epoch);

        if (block.timestamp < epochEnd + VOTING_WINDOW) {
            revert VotingWindowActive();
        }

        for (uint8 i = 1; i <= 10; ++i) {
            Decision d = Decision(i);

            uint256 totalWeight = sumWeights[epoch][d];

            uint16 value = _boundedDecisionValue(d, _currentDecisionValue(d));

            if (totalWeight > 0) {
                value = uint16(sumWeightedValues[epoch][d] / totalWeight);
            }

            finalizedValues[epoch][d] = value;

            results[i - 1] = value;

            strategy.applyDecision(d, value);
        }

        epochFinalized[epoch] = true;

        emit EpochFinalized(epoch, results);
    }

    function _currentDecisionValue(Decision d) internal view returns (uint16) {
        if (d == Decision.TVL_MIN_SUPPLY_USD) {
            return uint16(strategy.supplierDepositMinUsd() / 1e8);
        }
        if (d == Decision.TVL_MIN_SUPPLY_UPTIME_BPS) {
            return strategy.supplierUptimeThresholdBps();
        }
        if (d == Decision.BORROWER_MIN_LTV_BPS) {
            return _strategyUint16(bytes4(keccak256("borrowerLtvThresholdBps()")), BORROWER_MIN_LTV_BPS_BASE);
        }
        if (d == Decision.BORROWER_MIN_UPTIME_BPS) {
            return strategy.borrowerUptimeThresholdBps();
        }
        if (d == Decision.EMISSION_SUPPLIERS_SHARE_BPS) {
            return strategy.emissionSplitBps();
        }
        if (d == Decision.UNDISTRIBUTED_TO_NEXT_EPOCH_BPS) {
            return strategy.undistributedToNextEpochBps();
        }
        if (d == Decision.DAO_TVL_INCENTIVES_SHARE_BPS) {
            return strategy.cashflowToVotersBpsGov();
        }
        if (d == Decision.DAO_BURN_SHARE_BPS) {
            return strategy.supplyAdjustmentShareBpsGov();
        }
        if (d == Decision.DAO_KASPA_CORE_SHARE_BPS) {
            return strategy.coreFundingShareBpsGov();
        }
        if (d == Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS) {
            return strategy.milestoneTvlVsVestedBps();
        }
        revert InvalidDecision();
    }

    function _strategyUint16(bytes4 selector, uint16 fallbackValue) internal view returns (uint16) {
        (bool ok, bytes memory data) = address(strategy).staticcall(abi.encodeWithSelector(selector));
        if (!ok || data.length < 32) {
            return fallbackValue;
        }
        return uint16(uint256(bytes32(data)));
    }

    function _boundedDecisionValue(Decision d, uint16 value) internal view returns (uint16) {
        GovernorDecisionParams memory p = _decisionParams[d];
        if (value < p.minBps) return p.minBps;
        if (value > p.maxBps) return p.maxBps;
        return value;
    }

    function epochDecision(uint256 epoch, Decision decision) external view returns (uint16) {
        if (!epochFinalized[epoch]) {
            revert EpochNotFinalized();
        }

        if (decision == Decision.RESERVED) {
            revert InvalidDecision();
        }

        return finalizedValues[epoch][decision];
    }

    function decisionParams(Decision decision) external view returns (GovernorDecisionParams memory) {
        return _decisionParams[decision];
    }
}
