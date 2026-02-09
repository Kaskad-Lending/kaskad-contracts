// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {KaskadStrategy} from "../../src/dao/KaskadStrategy.sol";
import {SupplyAdjustment} from "../../src/utils/SupplyAdjustment.sol";
import {KaskadGovernor} from "../../src/dao/KaskadGovernor.sol";
import {KSKD} from "../../src/KSKD.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
import {BaseTest, MockScaledToken} from "../BaseTest.t.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";

contract KaskadStrategyTest is BaseTest {
    KaskadStrategy internal strategy;
    MockGovernorStrategy internal mockGov;
    ERC20Mintable internal basket;
    KSKD internal kskd;
    MockScaledToken internal aToken;
    MockScaledToken internal vToken;
    address internal timelock = address(this);
    address internal user = address(0xBEEF);

    function setUp() public override {
        super.setUp();
        basket = new ERC20Mintable("Basket", "B", 18);
        kskd = new KSKD(
            "Kaskad",
            "KSKD",
            address(this),
            address(0x2),
            address(0x3),
            address(0x4)
        );
        aToken = new MockScaledToken("aToken", "aT", 18);
        vToken = new MockScaledToken("vToken", "vT", 18);
        addReserve(address(token18), address(aToken), address(vToken), 1e8);
        aToken.mint(address(this), 1_000 ether);
        vToken.mint(address(this), 500 ether);
        pool.setAccountData(user, 150 * 1e8, 80 * 1e8, 2000);
        mockGov = new MockGovernorStrategy();
        strategy = new KaskadStrategy(
            basket,
            kskd,
            provider,
            timelock,
            block.timestamp
        );
        strategy.initialize(KaskadGovernor(address(mockGov)), address(0xBEEF));
    }

    function testApplyDecisionUpdatesFields() public {
        vm.prank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 120);
        assertEq(strategy.supplierDepositMinUsd(), 120 * 1e8);
        vm.prank(address(mockGov));
        strategy.applyDecision(
            DecisionParams.Decision.DAO_KASPA_CORE_SHARE_BPS,
            600
        );
        assertEq(strategy.coreFundingShareBpsGov(), 600);
        vm.expectRevert(KaskadStrategy.StrategyDecisionNotSupported.selector);
        vm.prank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.RESERVED, 0);
    }

    function testApplyDecisionOnlyGovernor() public {
        vm.expectRevert(KaskadStrategy.StrategyNotGovernor.selector);
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 100);
    }

    function testEligibilityCalculations() public {
        // Set activityTracker so we can call syncParticipation
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        vm.prank(tracker);
        strategy.syncParticipation(user);
        vm.warp(block.timestamp + 28 days);
        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertTrue(strategy.isEligibleSupplier(user, mockGov.currentEpoch()));
        pool.setAccountData(user, 150 * 1e8, 120 * 1e8, 2000);
        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertTrue(strategy.isEligibleBorrower(user, mockGov.currentEpoch()));
    }

    function testEligibilityFailsForLowCollateral() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        pool.setAccountData(user, 10 * 1e8, 0, 0);
        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertFalse(strategy.isEligibleSupplier(user, mockGov.currentEpoch()));
    }

    function testEligibilityFailsForLowLtv() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        pool.setAccountData(user, 150 * 1e8, 10 * 1e8, 1000);
        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertFalse(strategy.isEligibleBorrower(user, mockGov.currentEpoch()));
    }

    function testApplyDecisionAllSupported() public {
        vm.startPrank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 100);
        strategy.applyDecision(
            DecisionParams.Decision.TVL_MIN_SUPPLY_UPTIME_BPS,
            8500
        );
        strategy.applyDecision(
            DecisionParams.Decision.BORROWER_MIN_LTV_BPS,
            1800
        );
        strategy.applyDecision(
            DecisionParams.Decision.BORROWER_MIN_UPTIME_BPS,
            5200
        );
        strategy.applyDecision(
            DecisionParams.Decision.EMISSION_SUPPLIERS_SHARE_BPS,
            4500
        );
        strategy.applyDecision(
            DecisionParams.Decision.UNDISTRIBUTED_TO_NEXT_EPOCH_BPS,
            5000
        );
        strategy.applyDecision(
            DecisionParams.Decision.DAO_TVL_INCENTIVES_SHARE_BPS,
            6000
        );
        strategy.applyDecision(
            DecisionParams.Decision.DAO_BURN_SHARE_BPS,
            1700
        );
        strategy.applyDecision(
            DecisionParams.Decision.DAO_KASPA_CORE_SHARE_BPS,
            600
        );
        strategy.applyDecision(
            DecisionParams.Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS,
            5000
        );
        vm.stopPrank();
        assertEq(strategy.supplierDepositMinUsd(), 100 * 1e8);
        assertEq(strategy.supplierUptimeThresholdBps(), 8500);
        assertEq(strategy.borrowerLtvThresholdBps(), 1800);
        assertEq(strategy.borrowerUptimeThresholdBps(), 5200);
        assertEq(strategy.emissionSplitBps(), 4500);
        assertEq(strategy.undistributedToNextEpochBps(), 5000);
        assertEq(strategy.cashflowToVotersBpsGov(), 6000);
        assertEq(strategy.supplyAdjustmentShareBpsGov(), 1700);
        assertEq(strategy.coreFundingShareBpsGov(), 600);
        assertEq(strategy.milestoneTvlVsVestedBps(), 5000);
    }

    function testInitializeOnlyOnce() public {
        KaskadStrategy fresh = new KaskadStrategy(
            basket,
            kskd,
            provider,
            timelock,
            block.timestamp
        );
        fresh.initialize(KaskadGovernor(address(mockGov)), address(0x99));
        // Second call should revert (Initializable)
        vm.expectRevert();
        fresh.initialize(KaskadGovernor(address(mockGov)), address(0x99));
    }

    function testSetCoefficientsInvalidLambda() public {
        vm.prank(timelock);
        vm.expectRevert(KaskadStrategy.StrategyInvalidLambda.selector);
        strategy.setCoefficients(0, 1, 1);
    }
}

contract MockGovernorStrategy {
    mapping(uint256 => bool) public finalized;
    uint256 public epochValue;

    function setFinalized(uint256 epoch, bool status) external {
        finalized[epoch] = status;
    }

    function currentEpoch() external view returns (uint256) {
        return epochValue;
    }

    function epochFinalized(uint256 epoch) external view returns (bool) {
        return finalized[epoch];
    }
}
