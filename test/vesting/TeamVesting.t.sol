// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TeamVesting} from "../../src/vesting/TeamVesting.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";

contract TeamVestingTest is Test {
    TeamVesting internal vesting;
    ERC20Mintable internal kskd;
    address internal admin = address(this);
    address internal teamMember = address(0xBEEF);
    
    function setUp() public {
        kskd = new ERC20Mintable("KSKD", "KSKD", 18);
        vesting = new TeamVesting(kskd, admin);
        kskd.mint(address(vesting), 1_000_000 ether);
    }
    
    function testCreateVesting() public {
        vesting.createVesting(teamMember, 100 ether);
        
        (uint256 total, uint256 vested, uint256 claimed, uint256 claimable) = 
            vesting.getVestingInfo(teamMember);
        
        assertEq(total, 100 ether);
        assertEq(vested, 0); // Before cliff
        assertEq(claimed, 0);
        assertEq(claimable, 0);
    }
    
    function testClaimBeforeCliffReverts() public {
        vesting.createVesting(teamMember, 100 ether);
        
        vm.prank(teamMember);
        vm.expectRevert(TeamVesting.NothingToClaim.selector);
        vesting.claim();
    }
    
    function testClaimAfterCliff() public {
        vesting.createVesting(teamMember, 100 ether);
        
        // New params: 274 days cliff, 1065 days vesting
        // Warp to cliff + half of vesting (274 + 532 = 806 days)
        vm.warp(block.timestamp + 274 days + 532 days);
        
        uint256 claimable = vesting.getClaimable(teamMember);
        // ~50% of linear vesting (532/1065 ≈ 49.95%)
        assertApproxEqRel(claimable, 50 ether, 0.01e18); // 1% tolerance
        
        vm.prank(teamMember);
        vesting.claim();
        
        assertApproxEqRel(kskd.balanceOf(teamMember), 50 ether, 0.01e18);
    }
    
    function testFullyVested() public {
        vesting.createVesting(teamMember, 100 ether);
        
        // Warp to full vesting (cliff 274 days + vesting 1065 days)
        vm.warp(block.timestamp + 274 days + 1065 days);
        
        uint256 claimable = vesting.getClaimable(teamMember);
        assertEq(claimable, 100 ether);
        
        vm.prank(teamMember);
        vesting.claim();
        
        assertEq(kskd.balanceOf(teamMember), 100 ether);
    }
    
    function testCreateVestingBatch() public {
        address[] memory members = new address[](2);
        members[0] = address(0x1);
        members[1] = address(0x2);
        
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 50 ether;
        amounts[1] = 100 ether;
        
        vesting.createVestingBatch(members, amounts);
        
        assertEq(vesting.totalAllocated(), 150 ether);
        assertEq(vesting.getBeneficiariesCount(), 2);
    }
    
    function testRevokeVesting() public {
        vesting.createVesting(teamMember, 100 ether);
        
        // New params: 274 days cliff, 1065 days vesting
        // Warp past cliff + half of vesting (274 + 532 = 806 days)
        vm.warp(block.timestamp + 274 days + 532 days);
        
        // 532 days into 1065 day vesting ≈ 50%
        uint256 vestedBefore = vesting.getVested(teamMember);
        uint256 expectedUnvested = 100 ether - vestedBefore;
        
        uint256 adminBalanceBefore = kskd.balanceOf(admin);
        vesting.revokeVesting(teamMember);
        
        // Admin gets unvested tokens back
        assertApproxEqRel(kskd.balanceOf(admin) - adminBalanceBefore, expectedUnvested, 0.01e18);
        
        // Beneficiary can still claim vested portion
        (uint256 total, , , uint256 claimable) = vesting.getVestingInfo(teamMember);
        assertApproxEqRel(total, 50 ether, 0.01e18);
        assertApproxEqRel(claimable, 50 ether, 0.01e18);
    }
    
    function testCreateVestingUnauthorized() public {
        vm.prank(address(0xDEAD));
        vm.expectRevert();
        vesting.createVesting(teamMember, 100 ether);
    }
    
    function testCreateVestingDuplicate() public {
        vesting.createVesting(teamMember, 100 ether);
        vm.expectRevert(TeamVesting.VestingAlreadyExists.selector);
        vesting.createVesting(teamMember, 50 ether);
    }
    
    function testNoVestingSchedule() public {
        vm.prank(address(0xDEAD));
        vm.expectRevert(TeamVesting.NoVestingSchedule.selector);
        vesting.claim();
    }
}

