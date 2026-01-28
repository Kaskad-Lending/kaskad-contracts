// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BasketRevenueSplitter} from "../../src/revenue-splitter/BasketRevenueSplitter.sol";
import {Basket4626} from "../../src/utils/Basket4626.sol";
import {BaseTest} from "../BaseTest.t.sol";
import {WIKAS} from "../../src/mocks/WIKAS.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";

contract BasketRevenueSplitterTest is BaseTest {
    BasketRevenueSplitter internal splitter;
    Basket4626 internal basket;
    address internal recipientB = address(0xB);
    address internal receiver = address(0xC);
    WIKAS internal wkas;

    function setUp() public override {
        super.setUp();
        address[] memory toks = new address[](1);
        toks[0] = address(token18);
        basket = new Basket4626("Basket", "BASK", toks, oracle, address(this));
        wkas = new WIKAS();
        splitter = new BasketRevenueSplitter(
            address(basket),
            recipientB,
            3000,
            receiver,
            address(wkas)
        );
        oracle.setAssetPrice(address(token18), 1e8);
        token18.mint(address(splitter), 100 ether);
    }

    function testSplitRevenue() public {
        IERC20[] memory toks = new IERC20[](1);
        toks[0] = IERC20(address(token18));
        splitter.splitRevenue(toks);
        uint256 recipientShare = token18.balanceOf(recipientB);
        assertEq(recipientShare, 70 ether);
        assertGt(basket.balanceOf(receiver), 0);
    }

    function testSplitRevenueZeroBalance() public {
        IERC20[] memory toks = new IERC20[](1);
        toks[0] = IERC20(address(token6));
        splitter.splitRevenue(toks);
        assertEq(token6.balanceOf(recipientB), 0);
    }

    function testSplitRevenueUnknownToken() public {
        IERC20 unknown = IERC20(address(new ERC20Mintable("X", "X", 18)));
        IERC20[] memory toks = new IERC20[](1);
        toks[0] = unknown;
        splitter.splitRevenue(toks);
        assertEq(basket.balanceOf(receiver), 0);
    }
}

