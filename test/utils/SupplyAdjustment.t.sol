// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SupplyAdjustment} from "../../src/utils/SupplyAdjustment.sol";
import {Basket4626} from "../../src/utils/Basket4626.sol";
import {KSKD} from "../../src/KSKD.sol";
import {MockKSKD} from "../../src/mocks/MockKSKD.sol";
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

        // Deploy MockKSKD (with mint function for testing)
        kskd = new MockKSKD(
            "Kaskad",
            "KSKD",
            address(this),
            address(this),
            address(this),
            address(this)
        );

        // Mint tokens for testing
        token18.mint(address(this), 1_000_000 ether);

        // Deploy Basket
        address[] memory tokens = new address[](1);
        tokens[0] = address(token18);
        basket = new Basket4626("Basket", "BASK", tokens, oracle, admin);

        // Set prices
        oracle.setAssetPrice(address(token18), 1e8); // $1
        oracle.setAssetPrice(address(kskd), 1e8); // $1

        // Deploy SupplyAdjustment and initialize
        adjustment = new SupplyAdjustment();
        adjustment.initialize(kskd, oracle, basket, admin);
    }

    function testBasketImmutable() public view {
        assertEq(
            address(adjustment.BASKET()),
            address(basket),
            "Basket should be set"
        );
    }

    function testOwnerIsSet() public view {
        assertEq(adjustment.owner(), admin, "Owner should be set");
    }

    function testRedeemBasketSharesWithZeroBalance() public {
        // Should not revert with zero balance
        adjustment.redeemBasketShares();
    }

    function testRedeemBasketShares() public {
        // Deposit to basket first
        token18.approve(address(basket), 1000 ether);
        address[] memory tokens = new address[](1);
        tokens[0] = address(token18);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1000 ether;
        basket.depositBasket(tokens, amounts, address(this));

        // Transfer basket shares to adjustment
        uint256 shares = basket.balanceOf(address(this));
        basket.transfer(address(adjustment), shares);

        // Redeem
        adjustment.redeemBasketShares();

        // Check tokens were redeemed
        assertGt(
            token18.balanceOf(address(adjustment)),
            0,
            "Should have redeemed tokens"
        );
        assertEq(
            basket.balanceOf(address(adjustment)),
            0,
            "Should have no basket shares"
        );
    }

    function testSlippageSettings() public {
        assertEq(
            adjustment.slippageBps(),
            200,
            "Default slippage should be 2%"
        );

        adjustment.setSlippage(300);
        assertEq(adjustment.slippageBps(), 300, "Slippage should be 3%");

        vm.expectRevert(SupplyAdjustment.SlippageOutOfBounds.selector);
        adjustment.setSlippage(50); // Below min

        vm.expectRevert(SupplyAdjustment.SlippageOutOfBounds.selector);
        adjustment.setSlippage(600); // Above max
    }

    function testOnlyOwnerCanSetSlippage() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(
            abi.encodeWithSelector(
                Ownable.OwnableUnauthorizedAccount.selector,
                address(0xBAD)
            )
        );
        adjustment.setSlippage(300);
    }

    // ============ Tests for executeAdjustment ============

    function testExecuteAdjustment() public {
        // Setup: transfer assets to adjustment contract
        uint256 assetAmount = 1000 ether;
        token18.transfer(address(adjustment), assetAmount);

        // Mint KSKD to keeper and approve
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        // Get required KSKD (with 2% discount)
        uint256 requiredKskd = adjustment.getRequiredKskd(
            address(token18),
            assetAmount
        );
        // Expected: 1000 * (10000 - 200) / 10000 = 980 KSKD
        assertEq(
            requiredKskd,
            980 ether,
            "Should require 980 KSKD (2% discount)"
        );

        uint256 kskdSupplyBefore = kskd.totalSupply();
        uint256 keeperKskdBefore = kskd.balanceOf(keeper);

        // Execute adjustment
        vm.prank(keeper);
        adjustment.executeAdjustment(address(token18), assetAmount);

        // Verify keeper received assets
        assertEq(
            token18.balanceOf(keeper),
            assetAmount,
            "Keeper should receive assets"
        );

        // Verify KSKD was burned
        assertEq(
            kskd.totalSupply(),
            kskdSupplyBefore - requiredKskd,
            "KSKD should be burned"
        );
        assertEq(
            kskd.balanceOf(keeper),
            keeperKskdBefore - requiredKskd,
            "Keeper KSKD should decrease"
        );

        // Verify contract has no assets left
        assertEq(
            token18.balanceOf(address(adjustment)),
            0,
            "Contract should have no assets"
        );
    }

    function testExecuteAdjustmentPartialAmount() public {
        // Setup: transfer assets to adjustment contract
        token18.transfer(address(adjustment), 1000 ether);

        // Mint KSKD to keeper and approve
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        // Execute partial adjustment (only 500 tokens)
        uint256 partialAmount = 500 ether;
        vm.prank(keeper);
        adjustment.executeAdjustment(address(token18), partialAmount);

        // Verify keeper received partial amount
        assertEq(
            token18.balanceOf(keeper),
            partialAmount,
            "Keeper should receive partial amount"
        );

        // Verify contract still has remaining assets
        assertEq(
            token18.balanceOf(address(adjustment)),
            500 ether,
            "Contract should have remaining assets"
        );
    }

    function testExecuteAdjustmentRevertsOnInsufficientBalance() public {
        // Setup: no assets in adjustment contract
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        // Try to execute - should revert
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
        // Setup: transfer assets
        token18.transfer(address(adjustment), 1000 ether);
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        // Set oracle price to 0
        oracle.setAssetPrice(address(token18), 0);

        // Should revert with OraclePriceInvalid
        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustment.OraclePriceInvalid.selector);
        adjustment.executeAdjustment(address(token18), 1000 ether);
    }

    function testExecuteAdjustmentRevertsOnKskdOracleFailure() public {
        // Setup: transfer assets
        token18.transfer(address(adjustment), 1000 ether);
        kskd.mint(keeper, 2000 ether);
        vm.prank(keeper);
        kskd.approve(address(adjustment), type(uint256).max);

        // Set KSKD oracle price to 0
        oracle.setAssetPrice(address(kskd), 0);

        // Should revert with OraclePriceInvalid
        vm.prank(keeper);
        vm.expectRevert(SupplyAdjustment.OraclePriceInvalid.selector);
        adjustment.executeAdjustment(address(token18), 1000 ether);
    }

    function testGetRequiredKskdWithDifferentPrices() public {
        // Asset worth $2, KSKD worth $1
        oracle.setAssetPrice(address(token18), 2e8);
        oracle.setAssetPrice(address(kskd), 1e8);

        uint256 requiredKskd = adjustment.getRequiredKskd(
            address(token18),
            100 ether
        );
        // Expected: 100 * 2 * (10000-200) / 10000 = 196 KSKD
        assertEq(requiredKskd, 196 ether, "Should require 196 KSKD");
    }

    function testTransferOwnership() public {
        address newOwner = address(0xCAFE);

        adjustment.transferOwnership(newOwner);
        assertEq(adjustment.owner(), newOwner, "Owner should be updated");

        // Old owner should not be able to set slippage
        vm.expectRevert(
            abi.encodeWithSelector(
                Ownable.OwnableUnauthorizedAccount.selector,
                address(this)
            )
        );
        adjustment.setSlippage(300);

        // New owner should be able to
        vm.prank(newOwner);
        adjustment.setSlippage(300);
        assertEq(adjustment.slippageBps(), 300);
    }

    function testRenounceOwnership() public {
        adjustment.renounceOwnership();
        assertEq(adjustment.owner(), address(0), "Owner should be zero");

        // No one can set slippage now
        vm.expectRevert(
            abi.encodeWithSelector(
                Ownable.OwnableUnauthorizedAccount.selector,
                address(this)
            )
        );
        adjustment.setSlippage(300);
    }

    function testExecuteAdjustmentRevertsOnSequencerDown() public {
        // Sequencer down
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
