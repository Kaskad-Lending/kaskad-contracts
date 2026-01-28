// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SupplyAdjustment} from "../../src/utils/SupplyAdjustment.sol";
import {Basket4626} from "../../src/utils/Basket4626.sol";
import {KSKD} from "../../src/KSKD.sol";
import {BaseTest} from "../BaseTest.t.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract SupplyAdjustmentTest is BaseTest {
    SupplyAdjustment internal adjustment;
    KSKD internal kskd;
    Basket4626 internal basket;
    address internal admin = address(this);
    
    function setUp() public override {
        super.setUp();
        
        // Deploy KSKD
        kskd = new KSKD("Kaskad", "KSKD", address(this), address(this), address(this), address(this));
        
        // Mint tokens for testing
        token18.mint(address(this), 1_000_000 ether);
        
        // Deploy Basket
        address[] memory tokens = new address[](1);
        tokens[0] = address(token18);
        basket = new Basket4626("Basket", "BASK", tokens, oracle, admin);
        
        // Set prices
        oracle.setAssetPrice(address(token18), 1e8); // $1
        oracle.setAssetPrice(address(kskd), 1e8); // $1
        
        // Deploy SupplyAdjustment
        adjustment = new SupplyAdjustment(kskd, oracle, basket);
        adjustment.initialize(admin);
    }
    
    function testKeeperRewardConstant() public view {
        assertEq(adjustment.KEEPER_REWARD_BPS(), 50, "Keeper reward should be 0.5%");
    }
    
    function testBasketImmutable() public view {
        assertEq(address(adjustment.BASKET()), address(basket), "Basket should be set");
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
        assertGt(token18.balanceOf(address(adjustment)), 0, "Should have redeemed tokens");
        assertEq(basket.balanceOf(address(adjustment)), 0, "Should have no basket shares");
    }
    
    function testSlippageSettings() public {
        assertEq(adjustment.slippageBps(), 200, "Default slippage should be 2%");
        
        adjustment.setSlippage(300);
        assertEq(adjustment.slippageBps(), 300, "Slippage should be 3%");
        
        vm.expectRevert(SupplyAdjustment.SlippageOutOfBounds.selector);
        adjustment.setSlippage(50); // Below min
        
        vm.expectRevert(SupplyAdjustment.SlippageOutOfBounds.selector);
        adjustment.setSlippage(600); // Above max
    }
    
    function testOnlyAdminCanSetSlippage() public {
        vm.prank(address(0xBAD));
        vm.expectRevert(SupplyAdjustment.NotAdmin.selector);
        adjustment.setSlippage(300);
    }
}
