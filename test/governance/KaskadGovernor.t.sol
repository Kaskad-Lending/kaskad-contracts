// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KaskadGovernor} from "../../src/dao/KaskadGovernor.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";

contract KaskadGovernorTest is Test, DecisionParams {
    KaskadGovernor internal governor;
    MockStrategyGov internal strategy;
    address internal admin = address(this);

    function setUp() public {
        strategy = new MockStrategyGov();
        governor = new KaskadGovernor(strategy, admin, block.timestamp, 30 days);
        strategy.setGovernor(address(governor));
    }

    function testConstructorZeroReverts() public {
        vm.expectRevert(KaskadGovernor.StrategyZeroAddress.selector);
        new KaskadGovernor(MockStrategyGov(address(0)), admin, block.timestamp, 30 days);

        vm.expectRevert(abi.encodeWithSignature("OwnableInvalidOwner(address)", address(0)));
        new KaskadGovernor(strategy, address(0), block.timestamp, 30 days);
    }

    function testVoteAndFinalizeEpoch() public {
        strategy.setWeight(100);

        vm.warp(block.timestamp + 31 days);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
        vm.expectRevert(KaskadGovernor.AlreadyVoted.selector);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
        vm.warp(block.timestamp + 8 days);
        uint16[10] memory results = governor.finalizeEpoch(0);
        assertEq(results[0], 100);
        assertEq(results[1], 9000);
        assertEq(results[9], 5000);
    }

    function testVoteOutOfBoundsReverts() public {
        strategy.setWeight(10);
        vm.warp(block.timestamp + 31 days);
        vm.expectRevert(KaskadGovernor.ValueOutOfBounds.selector);
        governor.vote(Decision.BORROWER_MIN_LTV_BPS, 100);
    }

    function testVotingWindowStartIsInclusive() public {
        strategy.setWeight(10);
        vm.warp(governor.end(0));
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
        assertTrue(governor.hasVoted(0, address(this), Decision.TVL_MIN_SUPPLY_USD));
    }

    function testVotingWindowEndIsExclusive() public {
        strategy.setWeight(10);
        vm.warp(governor.end(0) + governor.VOTING_WINDOW());
        vm.expectRevert(KaskadGovernor.VotingWindowClosed.selector);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
    }

    function testFinalizeWindowStartIsInclusive() public {
        strategy.setWeight(10);
        vm.warp(governor.end(0));
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);

        vm.warp(governor.end(0) + governor.VOTING_WINDOW());
        uint16[10] memory results = governor.finalizeEpoch(0);
        assertEq(results[0], 100);
    }

    function testFinalizeTooEarly() public {
        strategy.setWeight(10);
        vm.expectRevert(KaskadGovernor.EpochTooEarly.selector);
        governor.finalizeEpoch(0);
    }

    function testDecisionParamsFromConstructor() public view {
        KaskadGovernor.GovernorDecisionParams memory p = governor.decisionParams(Decision.TVL_MIN_SUPPLY_USD);
        assertEq(p.minBps, 85);
        assertEq(p.maxBps, 115);
    }

    function testZeroWeightCannotVote() public {
        strategy.setWeight(0);

        vm.warp(block.timestamp + 31 days);
        vm.expectRevert(KaskadGovernor.ZeroWeight.selector);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
    }

    function testFinalizeTwiceReverts() public {
        strategy.setWeight(100);

        vm.warp(block.timestamp + 31 days);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
        vm.warp(block.timestamp + 8 days);
        governor.finalizeEpoch(0);
        vm.expectRevert(KaskadGovernor.EpochAlreadyFinalized.selector);
        governor.finalizeEpoch(0);
    }
}

contract MockStrategyGov is IKaskadStrategy {
    address public governor;
    uint256 private weight;
    uint16 public override supplierUptimeThresholdBps = 9000;
    uint16 public borrowerLtvThresholdBps = 1500;
    uint16 public override borrowerUptimeThresholdBps = 5500;
    uint256 public override supplierDepositMinUsd = 100e8;
    uint256 public override cachedTVL;
    uint16 public override emissionSplitBps = 5000;
    uint16 public override cashflowToVotersBpsGov = 5000;
    uint16 public override supplyAdjustmentShareBpsGov = 1500;
    uint16 public override coreFundingShareBpsGov = 500;
    uint16 public override milestoneTvlVsVestedBps = 5000;
    uint16 public override undistributedToNextEpochBps = 5000;

    function setGovernor(address g) external {
        governor = g;
    }

    function setWeight(uint256 w) external {
        weight = w;
    }

    function votingWeight(address) external view override returns (uint256) {
        return weight;
    }

    function notifyVote(address) external override {}

    function applyDecision(DecisionParams.Decision decision, uint16 value) external override {
        if (decision == DecisionParams.Decision.TVL_MIN_SUPPLY_USD) {
            supplierDepositMinUsd = uint256(value) * 1e8;
        } else if (decision == DecisionParams.Decision.TVL_MIN_SUPPLY_UPTIME_BPS) {
            supplierUptimeThresholdBps = value;
        } else if (decision == DecisionParams.Decision.BORROWER_MIN_LTV_BPS) {
            borrowerLtvThresholdBps = value;
        } else if (decision == DecisionParams.Decision.BORROWER_MIN_UPTIME_BPS) {
            borrowerUptimeThresholdBps = value;
        } else if (decision == DecisionParams.Decision.EMISSION_SUPPLIERS_SHARE_BPS) {
            emissionSplitBps = value;
        } else if (decision == DecisionParams.Decision.UNDISTRIBUTED_TO_NEXT_EPOCH_BPS) {
            undistributedToNextEpochBps = value;
        } else if (decision == DecisionParams.Decision.DAO_TVL_INCENTIVES_SHARE_BPS) {
            cashflowToVotersBpsGov = value;
        } else if (decision == DecisionParams.Decision.DAO_BURN_SHARE_BPS) {
            supplyAdjustmentShareBpsGov = value;
        } else if (decision == DecisionParams.Decision.DAO_KASPA_CORE_SHARE_BPS) {
            coreFundingShareBpsGov = value;
        } else if (decision == DecisionParams.Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS) {
            milestoneTvlVsVestedBps = value;
        }
    }

    function epochFinalized(uint256) external pure returns (bool) {
        return true;
    }

    function userEpochState(address)
        external
        pure
        override
        returns (uint256, uint256, uint256, uint64, uint64, uint64, bool, bool)
    {
        return (0, 0, 0, 0, 0, 0, false, false);
    }

    function isEligibleSupplier(address, uint256) external pure returns (bool) {
        return true;
    }

    function isEligibleBorrower(address, uint256) external pure returns (bool) {
        return true;
    }

    function syncParticipation(address) external override {}

    function syncForVoting(address) external override {}

    function resetSupplierEligibility(address) external override {}

    function resetBorrowerEligibility(address) external override {}

    function setActivityTracker(address) external override {}

    function getProtocolTVL() external pure returns (uint256) {
        return 0;
    }
}
