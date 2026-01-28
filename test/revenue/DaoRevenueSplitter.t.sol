// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {DaoRevenueSplitter} from "../../src/revenue-splitter/DaoRevenueSplitter.sol";
import {Basket4626} from "../../src/utils/Basket4626.sol";
import {BaseTest} from "../BaseTest.t.sol";
import {IDaoRevenueSplitter} from "../../src/interfaces/IDaoRevenueSplitter.sol";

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
        vm.expectRevert(IDaoRevenueSplitter.RangeOutOfBounds.selector);
        splitter.setCashflowToVotersBps(9000);
        splitter.setCashflowToVotersBps(7000);
        assertEq(splitter.cashflowToVotersBps(), 7000);
    }

    function testSplitUsesStrategyParamsAlways() public {
        splitter.initialize(address(strategy));
        uint256 amount = basket.balanceOf(address(this)) / 2;
        basket.approve(address(splitter), amount);
        splitter.split(amount, receiver);
        assertEq(basket.balanceOf(receiver), (amount * strategy.cashflowToVotersBpsGov()) / 10000);
        uint256 leftover = basket.balanceOf(address(splitter));
        assertEq(leftover, 0);
    }

    function testSplitRevertsWithoutStrategy() public {
        DaoRevenueSplitter fresh = new DaoRevenueSplitter(basket, address(this), treasuryAddr, coreWallet, supplyAdjustmentAddr, 5000, 500);
        basket.approve(address(fresh), 100);
        vm.expectRevert(IDaoRevenueSplitter.ZeroAddress.selector);
        fresh.split(100, receiver);
    }

    function testSplitUsesStrategyParams() public {
        splitter.initialize(address(strategy));
        uint256 amount = basket.balanceOf(address(this)) / 2;
        basket.approve(address(splitter), amount);
        splitter.split(amount, receiver);
        assertEq(basket.balanceOf(receiver), (amount * strategy.cashflowToVotersBpsGov()) / 10000);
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
        vm.expectRevert(IDaoRevenueSplitter.ZeroAmount.selector);
        splitter.split(0, receiver);
    }
    
    function testSplitIncludesBuybackShare() public {
        splitter.initialize(address(strategy));
        uint256 amount = basket.balanceOf(address(this)) / 2;
        basket.approve(address(splitter), amount);
        
        uint256 expectedVoters = (amount * strategy.cashflowToVotersBpsGov()) / 10000;
        uint256 expectedBuyback = (amount * strategy.supplyAdjustmentShareBpsGov()) / 10000;
        uint256 expectedCore = (amount * strategy.coreFundingShareBpsGov()) / 10000;
        uint256 expectedTreasury = amount - expectedVoters - expectedBuyback - expectedCore;
        
        splitter.split(amount, receiver);
        
        assertEq(basket.balanceOf(receiver), expectedVoters, "Voters share mismatch");
        assertEq(basket.balanceOf(supplyAdjustmentAddr), expectedBuyback, "Buyback share mismatch");
        assertEq(basket.balanceOf(coreWallet), expectedCore, "Core share mismatch");
        assertEq(basket.balanceOf(treasuryAddr), expectedTreasury, "Treasury share mismatch");
        assertEq(basket.balanceOf(address(splitter)), 0, "Splitter should have no remaining balance");
    }
    
    function testSetSupplyAdjustment() public {
        address newAddr = address(0xBB);
        splitter.setSupplyAdjustment(newAddr);
        assertEq(splitter.supplyAdjustment(), newAddr);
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

