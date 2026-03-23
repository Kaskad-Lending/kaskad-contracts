// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StKSKDVault} from "../../src/pools/StKSKDVault.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";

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

    /// @notice Test C-15 fix: Time dilution attack is prevented
    /// Existing stakers should NOT have their entryTime diluted by incoming transfers
    function testTimeDilutionAttackPrevented() public {
        // Victim stakes 1 KSKD for 365 days
        vm.startPrank(user);
        kskd.approve(address(vault), type(uint256).max);
        vault.stake(1 ether);
        uint256 victimOriginalEntry = vault.entryTime(user);
        vm.stopPrank();

        vm.warp(block.timestamp + 365 days);
        uint256 victimDurationBefore = vault.holdingDuration(user);
        assertGe(victimDurationBefore, 365 days - 1); // ~365 days

        // Attacker stakes 1M KSKD (simulating flash loan attack)
        vm.startPrank(other);
        kskd.approve(address(vault), type(uint256).max);
        // Mint more to simulate 1M
        kskd.mint(other, 1_000_000 ether);
        vault.stake(1_000_000 ether);

        // Attacker transfers all to victim
        vault.transfer(user, 1_000_000 ether);
        vm.stopPrank();

        // Weighted average entry: (oldEntry * 1 ether + now * 1_000_000 ether) / (1_000_001 ether)
        // Entry shifts toward block.timestamp, but victim's original time is proportionally preserved
        uint256 newEntry = vault.entryTime(user);
        uint256 expectedEntry = (victimOriginalEntry *
            1 ether +
            block.timestamp *
            1_000_000 ether) / (1_000_001 ether);
        assertEq(
            newEntry,
            expectedEntry,
            "Entry time follows weighted average formula"
        );

        // Victim's duration is proportionally preserved (not zeroed)
        uint256 victimDurationAfter = vault.holdingDuration(user);
        assertGt(victimDurationAfter, 0, "Duration should not be zero");

        // Duration is proportional to original share: ~365 days * 1/1_000_001
        uint256 expectedMinDuration = (victimDurationBefore * 1 ether) /
            (1_000_001 ether);
        assertGe(
            victimDurationAfter,
            expectedMinDuration,
            "Duration proportionally preserved"
        );

        // Victim now has 1M + 1 ether tokens
        assertEq(vault.balanceOf(user), 1_000_001 ether);
    }

    // ============ H-01: Pausable Tests ============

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
}
