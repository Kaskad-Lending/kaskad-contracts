// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StKSKDVault} from "../../src/pools/StKSKDVault.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";

contract StKSKDVaultTest is Test {
    StKSKDVault internal vault;
    ERC20Mintable internal kskd;

    address internal user = address(0x1);
    address internal other = address(0x2);

    function setUp() public {
        kskd = new ERC20Mintable("KSKD", "K", 18);
        vault = new StKSKDVault(kskd, "stKSKD", "STK", address(this));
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
        assertTrue(vault.transfer(other, 50 ether));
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
        vm.expectRevert(StKSKDVault.ZeroAmount.selector);
        vault.stake(0);
        vm.stopPrank();
    }

    function testUnstakeZeroReverts() public {
        vm.expectRevert(StKSKDVault.ZeroAmount.selector);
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

    function testTransferWeightedAveragesEntryTime() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(1 ether);
        uint256 entryBefore = vault.entryTime(user);
        vm.stopPrank();

        vm.warp(block.timestamp + 365 days);
        uint256 durationBefore = vault.holdingDuration(user);
        assertGe(durationBefore, 365 days - 1);

        vm.startPrank(other);
        kskd.approve(address(vault), type(uint256).max);
        kskd.mint(other, 1_000_000 ether);
        vault.stake(1_000_000 ether);
        assertTrue(vault.transfer(user, 1_000_000 ether));
        vm.stopPrank();

        uint256 entryAfter = vault.entryTime(user);
        assertGt(entryAfter, entryBefore, "entryTime advances on incoming transfer");

        assertApproxEqAbs(entryAfter, block.timestamp, 60, "entryTime near block.timestamp");

        uint256 durationAfter = vault.holdingDuration(user);
        assertLt(durationAfter, 1 days, "duration near zero after 1M-share transfer");

        assertEq(vault.balanceOf(user), 1_000_001 ether);
    }

    function testPauseBlocksStake() public {
        vault.pause();
        vm.startPrank(user);
        kskd.approve(address(vault), 100 ether);
        vm.expectRevert();
        vault.stake(100 ether);
        vm.stopPrank();
    }

    function testPauseBlocksUnstake() public {
        vm.startPrank(user);
        kskd.approve(address(vault), 100 ether);
        vault.stake(100 ether);
        vm.stopPrank();

        vault.pause();

        vm.prank(user);
        vm.expectRevert();
        vault.unstake(50 ether);
    }

    function testUnpauseRestoresOperations() public {
        vault.pause();
        vault.unpause();

        vm.startPrank(user);
        kskd.approve(address(vault), 100 ether);
        vault.stake(100 ether);
        assertEq(vault.balanceOf(user), 100 ether);
        vm.stopPrank();
    }

    function testOnlyOwnerCanPause() public {
        vm.prank(user);
        vm.expectRevert();
        vault.pause();
    }

    function testSetLockerOnlyOwner() public {
        vm.prank(user);
        vm.expectRevert();
        vault.setLocker(address(this));

        vault.setLocker(address(this));
        assertEq(vault.locker(), address(this));
    }

    function testLockForVotingBlocksTransferAndUnstakeUntilExpiry() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(100 ether);
        vm.stopPrank();

        vault.setLocker(address(this));
        uint256 unlockAt = block.timestamp + 7 days;
        vault.lockForVoting(user, unlockAt, 60 ether);

        assertEq(vault.lockedBalanceOf(user), 60 ether);
        assertEq(vault.unlockedBalanceOf(user), 40 ether);

        vm.startPrank(user);
        vm.expectRevert(StKSKDVault.Locked.selector);
        vault.transfer(other, 41 ether);
        vm.expectRevert(StKSKDVault.Locked.selector);
        vault.unstake(41 ether);
        assertTrue(vault.transfer(other, 40 ether));
        vm.stopPrank();

        assertEq(vault.balanceOf(user), 60 ether);
        assertEq(vault.lockedBalanceOf(user), 60 ether);

        vm.warp(unlockAt);
        assertEq(vault.lockedBalanceOf(user), 0);
        vm.prank(user);
        vault.unstake(60 ether);
        assertEq(vault.balanceOf(user), 0);
    }

    function testLockForVotingRequiresLockerAndShares() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(100 ether);
        vm.stopPrank();

        vm.expectRevert(StKSKDVault.Unauthorized.selector);
        vault.lockForVoting(user, block.timestamp + 1 days, 1 ether);

        vault.setLocker(address(this));
        vm.expectRevert(StKSKDVault.ZeroAmount.selector);
        vault.lockForVoting(user, block.timestamp + 1 days, 0);
    }

    function testSnapshotsAndRangeMinIgnoreIncomingBalanceSpam() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(100 ether);
        vm.stopPrank();

        uint256 snapshotTime = block.timestamp;

        vm.startPrank(other);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(100 ether);
        for (uint256 i; i < 16; ++i) {
            vm.warp(block.timestamp + 1);
            assertTrue(vault.transfer(user, 1 ether));
        }
        vm.stopPrank();

        assertEq(vault.balanceAt(user, snapshotTime), 100 ether);
        assertEq(vault.minBalanceBetween(user, snapshotTime, block.timestamp), 100 ether);
        assertEq(vault.balanceOf(user), 116 ether);
    }

    function testRangeMinDetectsTemporaryBalanceDecrease() public {
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(100 ether);
        vm.stopPrank();

        uint256 snapshotTime = block.timestamp;

        vm.warp(block.timestamp + 1);
        vm.prank(user);
        assertTrue(vault.transfer(other, 20 ether));

        vm.warp(block.timestamp + 1);
        vm.prank(other);
        assertTrue(vault.transfer(user, 20 ether));

        assertEq(vault.balanceAt(user, snapshotTime), 100 ether);
        assertEq(vault.balanceOf(user), 100 ether);
        assertEq(vault.minBalanceBetween(user, snapshotTime, block.timestamp), 80 ether);
    }
}
