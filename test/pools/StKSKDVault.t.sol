// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StKSKDVault} from "../../src/pools/StKSKDVault.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
import {IStKSKDVault} from "../../src/interfaces/IStKSKDVault.sol";

contract StKSKDVaultTest is Test {
    StKSKDVault internal vault;
    ERC20Mintable internal kskd;

    address internal user = address(0x1);
    address internal other = address(0x2);

    function setUp() public {
        kskd = new ERC20Mintable("KSKD", "K", 18);
        vault = new StKSKDVault(kskd, "stKSKD", "STK");
        kskd.mint(user, 1_000 ether);
        kskd.mint(other, 1_000 ether);
    }

    function testStakeUnstakeOneToOne() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        uint256 shares = vault.stake(100 ether);
        assertEq(shares, 100 ether);
        assertEq(vault.balanceOf(user), 100 ether);
        assertEq(vault.entryTime(user), block.timestamp);

        vm.warp(block.timestamp + 10 days);
        uint256 amount = vault.unstake(40 ether);
        assertEq(amount, 40 ether);
        assertEq(vault.balanceOf(user), 60 ether);
        assertGt(vault.entryTime(user), 0);
        vm.stopPrank();
    }

    function testTransferAdjustsEntryTime() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(100 ether);
        vm.warp(block.timestamp + 30 days);
        vault.transfer(other, 50 ether);
        vm.stopPrank();

        assertEq(vault.entryTime(other), block.timestamp);
        assertLt(vault.entryTime(user), block.timestamp);
    }

    function testUnstakeResetOnFullExit() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(20 ether);
        vm.warp(block.timestamp + 5 days);
        vault.unstake(20 ether);
        assertEq(vault.entryTime(user), 0);
        vm.stopPrank();
    }

    function testStakeZeroReverts() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vm.expectRevert(IStKSKDVault.ZeroAmount.selector);
        vault.stake(0);
        vm.stopPrank();
    }

    function testUnstakeZeroReverts() public {
        vm.expectRevert(IStKSKDVault.ZeroAmount.selector);
        vault.unstake(0);
    }

    function testUnstakeMoreThanBalanceReverts() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(10 ether);
        vm.expectRevert();
        vault.unstake(20 ether);
        vm.stopPrank();
    }
}

