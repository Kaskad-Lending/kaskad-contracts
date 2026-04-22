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
        vm.expectRevert(KaskadGovernor.AdminZeroAddress.selector);
        new KaskadGovernor(strategy, address(0), block.timestamp, 30 days);
    }

    function testVoteAndFinalizeEpoch() public {
        strategy.setWeight(100);
        // Bounds are set from constructor via DecisionParams
        vm.warp(block.timestamp + 31 days);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
        vm.expectRevert(KaskadGovernor.AlreadyVoted.selector);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
        vm.warp(block.timestamp + 8 days);
        uint16[10] memory results = governor.finalizeEpoch(0);
        assertEq(results[0], 100);
        assertEq(results[1], TVL_MIN_SUPPLY_UPTIME_BPS_MIN);
        assertEq(results[9], MILESTONE_TVL_VS_VESTED_SHARE_BPS_MIN);
    }

    function testVoteOutOfBoundsReverts() public {
        strategy.setWeight(10);
        vm.warp(block.timestamp + 31 days);
        vm.expectRevert(KaskadGovernor.ValueOutOfBounds.selector);
        governor.vote(Decision.BORROWER_MIN_LTV_BPS, 100);
    }

    function testFinalizeTooEarly() public {
        strategy.setWeight(10);
        vm.expectRevert(KaskadGovernor.EpochTooEarly.selector);
        governor.finalizeEpoch(0);
    }

    function testDecisionParamsFromConstructor() public view {
        // Bounds are immutable from constructor
        KaskadGovernor.GovernorDecisionParams memory p = governor.decisionParams(Decision.TVL_MIN_SUPPLY_USD);
        assertEq(p.minBps, 85); // TVL_MIN_SUPPLY_USD_MIN
        assertEq(p.maxBps, 115); // TVL_MIN_SUPPLY_USD_MAX
    }

    function testZeroWeightCannotVote() public {
        strategy.setWeight(0);
        // Bounds from constructor: 85-115
        vm.warp(block.timestamp + 31 days);
        vm.expectRevert(KaskadGovernor.ZeroWeight.selector);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
    }

    function testFinalizeTwiceReverts() public {
        strategy.setWeight(100);
        // Bounds from constructor: 85-115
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
    uint16 public supplierUptimeThresholdBps = 8000;
    uint16 public borrowerUptimeThresholdBps = 5500;
    uint256 public supplierDepositMinUsd = 100e8;
    uint256 public cachedTVL;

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

    function applyDecision(DecisionParams.Decision, uint16) external override {}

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

    function emissionSplitBps() external pure returns (uint16) {
        return 0;
    }

    function cashflowToVotersBpsGov() external pure returns (uint16) {
        return 0;
    }

    function supplyAdjustmentShareBpsGov() external pure returns (uint16) {
        return 0;
    }

    function coreFundingShareBpsGov() external pure returns (uint16) {
        return 0;
    }

    function milestoneTvlVsVestedBps() external pure returns (uint16) {
        return 0;
    }

    function undistributedToNextEpochBps() external pure returns (uint16) {
        return 0;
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

contract KaskadGovernorEpochHooksTest is Test, DecisionParams {
    event EpochHookFailed(uint256 indexed epoch, address indexed hook);

    KaskadGovernor internal governor;
    MockStrategyGov internal strategy;
    MockEmissionManager internal emissionManager;
    address internal admin = address(this);

    function setUp() public {
        strategy = new MockStrategyGov();
        governor = new KaskadGovernor(strategy, admin, block.timestamp, 30 days);
        strategy.setGovernor(address(governor));
        emissionManager = new MockEmissionManager();
    }

    function testSetEmissionManager() public {
        assertEq(governor.emissionManager(), address(0));
        governor.setEmissionManager(address(emissionManager));
        assertEq(governor.emissionManager(), address(emissionManager));
    }

    function testSetEmissionManagerOnlyAdmin() public {
        vm.prank(address(0xBAD));
        vm.expectRevert();
        governor.setEmissionManager(address(emissionManager));
    }

    function testFinalizeEpochTriggersEmissionHook() public {
        governor.setEmissionManager(address(emissionManager));
        strategy.setWeight(100);

        // Warp to after epoch 0
        vm.warp(block.timestamp + 31 days);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);

        // Warp past voting window
        vm.warp(block.timestamp + 8 days);

        // Finalize epoch 0
        governor.finalizeEpoch(0);

        // Verify hook was called
        assertEq(emissionManager.lastDistributedEpoch(), 0);
    }

    function testFinalizeEpochDoesNotRevertWhenEmissionHookFails() public {
        MockRevertingEmissionManager revertingEmissionManager = new MockRevertingEmissionManager();

        governor.setEmissionManager(address(revertingEmissionManager));
        strategy.setWeight(100);

        vm.warp(block.timestamp + 31 days);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
        vm.warp(block.timestamp + 8 days);

        vm.expectEmit(address(governor));
        emit EpochHookFailed(0, address(revertingEmissionManager));
        governor.finalizeEpoch(0);

        assertTrue(governor.epochFinalized(0));
        assertEq(governor.epochDecision(0, Decision.TVL_MIN_SUPPLY_USD), 100);
    }
}

contract MockEmissionManager {
    uint256 public lastDistributedEpoch;

    function maybeDistributeEpoch(uint256 epoch) external returns (bool) {
        lastDistributedEpoch = epoch;
        return true;
    }
}

contract MockRevertingEmissionManager {
    function maybeDistributeEpoch(uint256) external pure returns (bool) {
        revert("HOOK_REVERT");
    }
}
