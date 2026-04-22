// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Basket4626} from "../../src/utils/Basket4626.sol";
import {BaseTest, MockScaledToken, MockAaveOracle} from "../BaseTest.t.sol";

contract Basket4626Test is BaseTest {
    Basket4626 internal basket;
    address internal timelock = address(this);

    function setUp() public override {
        super.setUp();
        address[] memory toks = new address[](2);
        toks[0] = address(token18);
        toks[1] = address(token6);
        basket = new Basket4626("Basket", "BASK", toks, oracle, timelock);
        token18.mint(address(this), 1_000 ether);
        token6.mint(address(this), 1_000_000_000);
        oracle.setAssetPrice(address(token18), 1e8);
        oracle.setAssetPrice(address(token6), 1e8);
        token18.approve(address(basket), type(uint256).max);
        token6.approve(address(basket), type(uint256).max);
        uint256[] memory initAmts = new uint256[](2);
        initAmts[0] = 1 ether;
        initAmts[1] = 1_000_000;
        basket.depositBasket(toks, initAmts, address(this));
    }

    function testTotalAssetsAndConversions() public {
        address[] memory toks = new address[](2);
        toks[0] = address(token18);
        toks[1] = address(token6);
        uint256[] memory amts = new uint256[](2);
        amts[0] = 10 ether;
        amts[1] = 1_000_000;
        uint256 assetsBefore = basket.totalAssets();
        uint256 sharesBefore = basket.balanceOf(address(this));
        uint256 shares = basket.depositBasket(toks, amts, address(this));
        uint256 added = (10 ether * 1e8) / 1e18 + (1_000_000 * 1e8) / 1e6;
        assertEq(basket.totalAssets() - assetsBefore, added);
        assertEq(basket.balanceOf(address(this)) - sharesBefore, shares);
        assertEq(basket.convertToAssets(shares), (basket.totalAssets() * shares) / basket.totalSupply());
    }

    function testPreviewDepositChecksAllowed() public {
        oracle.setAssetPrice(address(token18), 1e8);
        address[] memory toks = new address[](1);
        toks[0] = address(token18);
        uint256[] memory amts = new uint256[](1);
        amts[0] = 1 ether;
        (uint256 shares, uint256 assets) = basket.previewDepositBasket(toks, amts);
        assertEq(assets, (1 ether * 1e8) / 1e18);
        assertGt(shares, 0);
        basket.allowToken(address(token18), false);
        vm.expectRevert(Basket4626.NotAllowed.selector);
        basket.previewDepositBasket(toks, amts);
    }

    function testRedeemProRataRespectsDisabledToken() public {
        token18.approve(address(basket), type(uint256).max);
        token6.approve(address(basket), type(uint256).max);
        address[] memory toks = new address[](2);
        toks[0] = address(token18);
        toks[1] = address(token6);
        uint256[] memory amts = new uint256[](2);
        amts[0] = 2 ether;
        amts[1] = 2_000_000;
        basket.depositBasket(toks, amts, address(this));
        basket.allowToken(address(token6), false);
        (address[] memory outTokens, uint256[] memory amounts) =
            basket.redeemProRata(basket.balanceOf(address(this)) / 2, address(this));
        assertEq(outTokens.length, 2);
        assertEq(amounts[1], 0);
        assertGt(amounts[0], 0);
    }

    function testDepositRevertsWhenTokenDisabled() public {
        basket.allowToken(address(token18), false);
        address[] memory toks = new address[](1);
        toks[0] = address(token18);
        uint256[] memory amts = new uint256[](1);
        amts[0] = 1 ether;
        vm.expectRevert(Basket4626.NotAllowed.selector);
        basket.depositBasket(toks, amts, address(this));
    }

    function testDepositZeroPriceReverts() public {
        oracle.setAssetPrice(address(token18), 0);
        address[] memory toks = new address[](1);
        toks[0] = address(token18);
        uint256[] memory amts = new uint256[](1);
        amts[0] = 1 ether;
        vm.expectRevert(Basket4626.ZeroAmount.selector);
        basket.depositBasket(toks, amts, address(this));
    }

    function testRedeemAllSharesClearsSupply() public {
        uint256 totalShares = basket.balanceOf(address(this));
        basket.redeemProRata(totalShares, address(this));
        assertEq(basket.balanceOf(address(this)), 0);
    }

    function testConvertToSharesAndAssetsConsistency() public {
        uint256 assets = basket.totalAssets();
        uint256 shares = basket.totalSupply();
        if (shares == 0) return;
        assertEq(basket.convertToAssets(shares), assets);
        assertEq(basket.convertToShares(assets), shares);
    }
}

