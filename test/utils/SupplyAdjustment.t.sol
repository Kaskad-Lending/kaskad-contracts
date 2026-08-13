// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SupplyAdjustment} from "../../src/utils/SupplyAdjustment.sol";
import {Basket4626} from "../../src/utils/Basket4626.sol";
import {KSKD} from "../../src/KSKD.sol";
import {MockKSKD} from "../mocks/MockKSKD.sol";
import {BaseTest} from "../BaseTest.t.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

contract SupplyAdjustmentTest is BaseTest {
    SupplyAdjustment internal adjustment;
    MockKSKD internal kskd;
    Basket4626 internal basket;
    address internal admin = address(this);
    address internal keeper = address(0xBEEF);

    function setUp() public override {
        super.setUp();

        kskd = new MockKSKD(address(this));

        token18.mint(address(this), 1_000_000 ether);

        address[] memory tokens = new address[](1);
        tokens[0] = address(token18);
        basket = new Basket4626("Basket", "BASK", tokens, oracle, admin);

        oracle.setAssetPrice(address(token18), 1e8);
        oracle.setAssetPrice(address(kskd), 1e8);

        adjustment = new SupplyAdjustment();
        adjustment.initialize(kskd, oracle, basket, admin);
    }

    function testBasketImmutable() public view {
        assertEq(address(adjustment.BASKET()), address(basket), "Basket should be set");
    }

    function testOwnerIsSet() public view {
        assertEq(adjustment.owner(), admin, "Owner should be set");
    }

    function testRedeemBasketSharesWithZeroBalance() public {
        adjustment.redeemBasketShares();
    }

    function testRedeemBasketShares() public {
        token18.approve(address(basket), 1000 ether);
        address[] memory tokens = new address[](1);
        tokens[0] = address(token18);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1000 ether;
        basket.depositBasket(tokens, amounts, address(this));

        uint256 shares = basket.balanceOf(address(this));
        basket.transfer(address(adjustment), shares);

        adjustment.redeemBasketShares();

        assertGt(token18.balanceOf(address(adjustment)), 0, "Should have redeemed tokens");
        assertEq(basket.balanceOf(address(adjustment)), 0, "Should have no basket shares");
    }

    function testSlippageSettings() public {
        assertEq(adjustment.slippageBps(), 200, "Default slippage should be 2%");

        adjustment.setSlippage(300);
        assertEq(adjustment.slippageBps(), 300, "Slippage should be 3%");

        vm.expectRevert(SupplyAdjustment.SlippageOutOfBounds.selector);
        adjustment.setSlippage(50);

        vm.expectRevert(SupplyAdjustment.SlippageOutOfBounds.selector);
        adjustment.setSlippage(600);
    }

    function testOnlyOwnerCanSetSlippage() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(0xBAD)));
        adjustment.setSlippage(300);
    }

    function testExecuteAdjustment() public {
        uint256 assetAmount = 1000 ether;
        token18.transfer(address(adjustment), assetAmount);

        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        uint256 requiredKskd = adjustment.getRequiredKskd(address(token18), assetAmount);

        assertEq(requiredKskd, 980 ether, "Should require 980 KSKD (2% discount)");

        uint256 kskdSupplyBefore = kskd.totalSupply();
        uint256 keeperKskdBefore = kskd.balanceOf(keeper);

        vm.prank(keeper);
        adjustment.executeAdjustment(address(token18), assetAmount);

        assertEq(token18.balanceOf(keeper), assetAmount, "Keeper should receive assets");

        assertEq(kskd.totalSupply(), kskdSupplyBefore - requiredKskd, "KSKD should be burned");
        assertEq(kskd.balanceOf(keeper), keeperKskdBefore - requiredKskd, "Keeper KSKD should decrease");

        assertEq(token18.balanceOf(address(adjustment)), 0, "Contract should have no assets");
    }

    function testExecuteAdjustmentPartialAmount() public {
        token18.transfer(address(adjustment), 1000 ether);

        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        uint256 partialAmount = 500 ether;
        vm.prank(keeper);
        adjustment.executeAdjustment(address(token18), partialAmount);

        assertEq(token18.balanceOf(keeper), partialAmount, "Keeper should receive partial amount");

        assertEq(token18.balanceOf(address(adjustment)), 500 ether, "Contract should have remaining assets");
    }

    function testExecuteAdjustmentRevertsOnInsufficientBalance() public {
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustment.InsufficientBalance.selector);
        adjustment.executeAdjustment(address(token18), 1000 ether);
    }

    function testExecuteAdjustmentRevertsOnZeroAmount() public {
        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustment.ZeroAmount.selector);
        adjustment.executeAdjustment(address(token18), 0);
    }

    function testExecuteAdjustmentRevertsOnZeroAddress() public {
        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustment.ZeroAddress.selector);
        adjustment.executeAdjustment(address(0), 1000 ether);
    }

    function testExecuteAdjustmentRevertsOnOracleFailure() public {
        token18.transfer(address(adjustment), 1000 ether);
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        oracle.setAssetPrice(address(token18), 0);

        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustment.OraclePriceInvalid.selector);
        adjustment.executeAdjustment(address(token18), 1000 ether);
    }

    function testExecuteAdjustmentRevertsOnKskdOracleFailure() public {
        token18.transfer(address(adjustment), 1000 ether);
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        oracle.setAssetPrice(address(kskd), 0);

        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustment.OraclePriceInvalid.selector);
        adjustment.executeAdjustment(address(token18), 1000 ether);
    }

    function testGetRequiredKskdWithDifferentPrices() public {
        oracle.setAssetPrice(address(token18), 2e8);
        oracle.setAssetPrice(address(kskd), 1e8);

        uint256 requiredKskd = adjustment.getRequiredKskd(address(token18), 100 ether);

        assertEq(requiredKskd, 196 ether, "Should require 196 KSKD");
    }

    function testTransferOwnership() public {
        address newOwner = address(0xCAFE);

        adjustment.transferOwnership(newOwner);
        assertEq(adjustment.owner(), newOwner, "Owner should be updated");

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        adjustment.setSlippage(300);

        vm.prank(newOwner);
        adjustment.setSlippage(300);
        assertEq(adjustment.slippageBps(), 300);
    }

    function testRenounceOwnership() public {
        adjustment.renounceOwnership();
        assertEq(adjustment.owner(), address(0), "Owner should be zero");

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(this)));
        adjustment.setSlippage(300);
    }

    function testExecuteAdjustmentRevertsOnSequencerDown() public {
        sequencer.setAnswer(true, block.timestamp);

        token18.transfer(address(adjustment), 1000 ether);
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustment.OracleSentinelCheckFailed.selector);
        adjustment.executeAdjustment(address(token18), 1000 ether);
    }
}
