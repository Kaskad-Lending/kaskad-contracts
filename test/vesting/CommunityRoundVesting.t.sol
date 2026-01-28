// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {CommunityRoundVesting} from "../../src/vesting/CommunityRoundVesting.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";

contract CommunityRoundVestingTest is Test {
    CommunityRoundVesting internal vesting;
    ERC20Mintable internal kskd;
    address internal admin = address(this);
    address internal user = address(0x1);

    function setUp() public {
        kskd = new ERC20Mintable("KSKD", "K", 18);
        vesting = new CommunityRoundVesting(kskd, admin);
        kskd.mint(address(vesting), 1_000_000 ether);
        kskd.mint(address(this), 100 ether);
        kskd.approve(address(vesting), type(uint256).max);
        vesting.createVesting(user, CommunityRoundVesting.Round.ROUND_1, 100 ether);
    }

    function testClaimVestedRespectsCliff() public {
        vm.warp(block.timestamp + vesting.ROUND_1_CLIFF());
        vm.prank(user);
        vesting.claimVested();
        assertGt(kskd.balanceOf(user), 0);
    }

    function testClaimMilestoneBonus() public {
        vesting.initialize(address(this));
        vm.prank(address(this));
        vesting.receiveMilestoneRewards(20 ether);
        vm.prank(address(0xAB));
        vm.expectRevert(CommunityRoundVesting.NoVestingSchedule.selector);
        vesting.claimMilestoneBonus();
        vm.prank(user);
        vesting.claimMilestoneBonus();
        assertGt(kskd.balanceOf(user), 0);
    }

    function testClaimAll() public {
        vm.warp(block.timestamp + vesting.ROUND_1_CLIFF() + 200 days);
        vesting.initialize(address(this));
        vesting.receiveMilestoneRewards(40 ether);
        vm.prank(user);
        vesting.claimAll();
        assertGt(kskd.balanceOf(user), 0);
    }

    function testCreateVestingOnlyAdmin() public {
        vm.prank(address(0xB));
        vm.expectRevert();
        vesting.createVesting(address(0xC), CommunityRoundVesting.Round.ROUND_2, 10 ether);
    }

    function testClaimVestedBeforeCliffGetsTgeOnly() public {
        vm.prank(user);
        vesting.claimVested();
        assertEq(kskd.balanceOf(user), 10 ether);
    }

    function testClaimMilestoneBonusTwiceReverts() public {
        vesting.initialize(address(this));
        vesting.receiveMilestoneRewards(10 ether);
        vm.prank(user);
        vesting.claimMilestoneBonus();
        vm.prank(user);
        vm.expectRevert(CommunityRoundVesting.NothingToClaim.selector);
        vesting.claimMilestoneBonus();
    }

    function testClaimAllNoScheduleReverts() public {
        vm.prank(address(0x77));
        vm.expectRevert(CommunityRoundVesting.NoVestingSchedule.selector);
        vesting.claimAll();
    }
}

