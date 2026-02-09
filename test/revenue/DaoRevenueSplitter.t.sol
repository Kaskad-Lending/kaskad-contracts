// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {DaoRevenueSplitter} from "../../src/revenue-splitter/DaoRevenueSplitter.sol";
import {Basket4626} from "../../src/utils/Basket4626.sol";
import {BaseTest} from "../BaseTest.t.sol";

contract DaoRevenueSplitterTest is BaseTest {
    DaoRevenueSplitter internal splitter;
    Basket4626 internal basket;
    address internal adminAddr = address(this);
    address internal treasuryAddr = address(0xBEEF);
    address internal coreWallet = address(0xC0);
    address internal supplyAdjustmentAddr = address(0xAD);
    address internal receiver = address(0xAA);
    MockStrategyShares internal strategy;

    function setUp() public override {
        super.setUp();
        address[] memory toks = new address[](1);
        toks[0] = address(token18);
        basket = new Basket4626("Basket", "BASK", toks, oracle, adminAddr);
        oracle.setAssetPrice(address(token18), 1e8);
        splitter = new DaoRevenueSplitter(
            basket,
            adminAddr,
            treasuryAddr,
            coreWallet,
            supplyAdjustmentAddr,
            6000,
            500
        );
        strategy = new MockStrategyShares();
        token18.mint(address(this), 100 ether);
        token18.approve(address(basket), type(uint256).max);
        address[] memory tkns = new address[](1);
        tkns[0] = address(token18);
        uint256[] memory amts = new uint256[](1);
        amts[0] = 100 ether;
        basket.depositBasket(tkns, amts, address(this));
    }

    function testSettersBounds() public {
        vm.expectRevert(DaoRevenueSplitter.RangeOutOfBounds.selector);
        splitter.setCashflowToVotersBps(9000);
        splitter.setCashflowToVotersBps(7000);
        assertEq(splitter.cashflowToVotersBps(), 7000);
    }

    function testSplitUsesStrategyParamsAlways() public {
        splitter.initialize(address(strategy));
        uint256 amount = basket.balanceOf(address(this)) / 2;
        basket.approve(address(splitter), amount);
        splitter.split(amount, receiver);
        assertEq(
            basket.balanceOf(receiver),
            (amount * strategy.cashflowToVotersBpsGov()) / 10000
        );
        uint256 leftover = basket.balanceOf(address(splitter));
        assertEq(leftover, 0);
    }

    function testSplitRevertsWithoutStrategy() public {
        DaoRevenueSplitter fresh = new DaoRevenueSplitter(
            basket,
            address(this),
            treasuryAddr,
            coreWallet,
            supplyAdjustmentAddr,
            5000,
            500
        );
        basket.approve(address(fresh), 100);
        vm.expectRevert(DaoRevenueSplitter.ZeroAddress.selector);
        fresh.split(100, receiver);
    }

    function testSplitUsesStrategyParams() public {
        splitter.initialize(address(strategy));
        uint256 amount = basket.balanceOf(address(this)) / 2;
        basket.approve(address(splitter), amount);
        splitter.split(amount, receiver);
        assertEq(
            basket.balanceOf(receiver),
            (amount * strategy.cashflowToVotersBpsGov()) / 10000
        );
    }

    function testSetCashflowUnauthorized() public {
        vm.prank(address(0xB));
        vm.expectRevert();
        splitter.setCashflowToVotersBps(6000);
    }

    function testInitializeOnlyOnce() public {
        splitter.initialize(address(strategy));
        vm.expectRevert();
        splitter.initialize(address(strategy));
    }

    function testSplitZeroReverts() public {
        vm.expectRevert(DaoRevenueSplitter.ZeroAmount.selector);
        splitter.split(0, receiver);
    }

    function testSplitIncludesBuybackShare() public {
        splitter.initialize(address(strategy));
        uint256 amount = basket.balanceOf(address(this)) / 2;
        basket.approve(address(splitter), amount);

        uint256 expectedVoters = (amount * strategy.cashflowToVotersBpsGov()) /
            10000;
        uint256 expectedBuyback = (amount *
            strategy.supplyAdjustmentShareBpsGov()) / 10000;
        uint256 expectedCore = (amount * strategy.coreFundingShareBpsGov()) /
            10000;
        uint256 expectedTreasury = amount -
            expectedVoters -
            expectedBuyback -
            expectedCore;

        splitter.split(amount, receiver);

        assertEq(
            basket.balanceOf(receiver),
            expectedVoters,
            "Voters share mismatch"
        );
        assertEq(
            basket.balanceOf(supplyAdjustmentAddr),
            expectedBuyback,
            "Buyback share mismatch"
        );
        assertEq(
            basket.balanceOf(coreWallet),
            expectedCore,
            "Core share mismatch"
        );
        assertEq(
            basket.balanceOf(treasuryAddr),
            expectedTreasury,
            "Treasury share mismatch"
        );
        assertEq(
            basket.balanceOf(address(splitter)),
            0,
            "Splitter should have no remaining balance"
        );
    }

    function testSetSupplyAdjustment() public {
        address newAddr = address(0xBB);
        splitter.setSupplyAdjustment(newAddr);
        assertEq(splitter.supplyAdjustment(), newAddr);
    }

    // ============ H-01: Pausable Tests ============

    function testPauseBlocksSplit() public {
        splitter.initialize(address(strategy));
        splitter.pause();
        uint256 amount = basket.balanceOf(address(this)) / 2;
        basket.approve(address(splitter), amount);
        vm.expectRevert();
        splitter.split(amount, receiver);
    }

    function testUnpauseRestoresSplit() public {
        splitter.initialize(address(strategy));
        splitter.pause();
        splitter.unpause();
        uint256 amount = basket.balanceOf(address(this)) / 2;
        basket.approve(address(splitter), amount);
        splitter.split(amount, receiver);
        assertGt(basket.balanceOf(receiver), 0);
    }

    function testOnlyAdminCanPause() public {
        vm.prank(address(0xBAD));
        vm.expectRevert();
        splitter.pause();
    }
}

contract MockStrategyShares {
    function cashflowToVotersBpsGov() external pure returns (uint16) {
        return 5500;
    }

    function supplyAdjustmentShareBpsGov() external pure returns (uint16) {
        return 1500; // 15% to buyback
    }

    function coreFundingShareBpsGov() external pure returns (uint16) {
        return 600;
    }
}

/// @notice Mock strategy that returns BPS values summing to > 100%
contract MockStrategyOverflow {
    function cashflowToVotersBpsGov() external pure returns (uint16) {
        return 8000; // 80%
    }

    function supplyAdjustmentShareBpsGov() external pure returns (uint16) {
        return 2000; // 20%
    }

    function coreFundingShareBpsGov() external pure returns (uint16) {
        return 750; // 7.5%
    }
    // Total: 107.5%
}

contract DaoRevenueSplitterOverflowTest is BaseTest {
    DaoRevenueSplitter internal splitter;
    Basket4626 internal basket;
    address internal treasuryAddr = address(0xBEEF);
    address internal coreWallet = address(0xC0);
    address internal supplyAdjustmentAddr = address(0xAD);
    address internal receiver = address(0xAA);
    MockStrategyOverflow internal strategy;

    function setUp() public override {
        super.setUp();
        address[] memory toks = new address[](1);
        toks[0] = address(token18);
        basket = new Basket4626("Basket", "BASK", toks, oracle, address(this));
        oracle.setAssetPrice(address(token18), 1e8);
        splitter = new DaoRevenueSplitter(
            basket,
            address(this),
            treasuryAddr,
            coreWallet,
            supplyAdjustmentAddr,
            6000,
            500
        );
        strategy = new MockStrategyOverflow();
        splitter.initialize(address(strategy));

        token18.mint(address(this), 100 ether);
        token18.approve(address(basket), type(uint256).max);
        address[] memory tkns = new address[](1);
        tkns[0] = address(token18);
        uint256[] memory amts = new uint256[](1);
        amts[0] = 100 ether;
        basket.depositBasket(tkns, amts, address(this));
    }

    /// @notice Test C-17 fix: split should not revert when BPS sum > 100%
    function testSplitNormalizesOverflowBps() public {
        uint256 amount = basket.balanceOf(address(this));
        basket.approve(address(splitter), amount);

        // Should NOT revert despite 107.5% total BPS
        splitter.split(amount, receiver);

        // Verify normalization: 80/107.5 ≈ 74.4%, 20/107.5 ≈ 18.6%, 7.5/107.5 ≈ 7%
        uint256 totalBps = 8000 + 2000 + 750; // 10750
        uint256 expectedVoters = (amount * 8000) / totalBps;
        uint256 expectedBuyback = (amount * 2000) / totalBps;
        uint256 expectedCore = (amount * 750) / totalBps;
        uint256 expectedTreasury = amount -
            expectedVoters -
            expectedBuyback -
            expectedCore;

        assertEq(
            basket.balanceOf(receiver),
            expectedVoters,
            "Voters share mismatch"
        );
        assertEq(
            basket.balanceOf(supplyAdjustmentAddr),
            expectedBuyback,
            "Buyback share mismatch"
        );
        assertEq(
            basket.balanceOf(coreWallet),
            expectedCore,
            "Core share mismatch"
        );
        assertEq(
            basket.balanceOf(treasuryAddr),
            expectedTreasury,
            "Treasury gets remainder"
        );
        assertEq(
            basket.balanceOf(address(splitter)),
            0,
            "Splitter should have no remaining balance"
        );

        // Treasury should be minimal (just rounding dust)
        assertLt(
            expectedTreasury,
            10,
            "Treasury should be near zero in overflow case"
        );
    }
}
