// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {CommunityRoundVesting} from "../../src/vesting/CommunityRoundVesting.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";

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
        vesting.createVesting(user, 100 ether);
    }

    function _startVestingNow(CommunityRoundVesting target) internal {
        uint256 startTimestamp = block.timestamp;
        if (startTimestamp == 0) {
            startTimestamp = 1;
            vm.warp(startTimestamp);
        }

        target.startVestingAt(startTimestamp);
    }

    function testMainnetRoundOneTermsMatchDocs() public view {
        assertEq(vesting.ROUND_1_TGE_BPS(), 1000);
        assertEq(vesting.ROUND_1_CLIFF(), 180 days);
        assertEq(vesting.ROUND_1_VESTING(), 540 days);
    }

    function testStartVestingAtCurrentTimestampAllowsLateInvestors() public {
        vm.warp(1_234_567_890);

        _startVestingNow(vesting);

        assertEq(vesting.vestingStarted(), true);
        assertEq(vesting.tgeTimestamp(), 1_234_567_890);

        vesting.createVesting(address(0x2), 50 ether);

        assertEq(vesting.getHolderCount(), 2);
        assertEq(vesting.totalVestingAmount(), 150 ether);
        assertEq(vesting.getClaimableVested(address(0x2)), 5 ether);
        assertEq(vesting.getScheduleStartTimestamp(user), 1_234_567_890);
        assertEq(vesting.getScheduleStartTimestamp(address(0x2)), 1_234_567_890);
    }

    function testStartVestingAtUsesExactFutureTimestamp() public {
        uint256 scheduledTge = 2_100_000_000;
        vm.warp(scheduledTge - 2 hours);

        vesting.startVestingAt(scheduledTge);

        assertEq(vesting.vestingStarted(), true);
        assertEq(vesting.tgeTimestamp(), scheduledTge);
        assertEq(vesting.getScheduleStartTimestamp(user), scheduledTge);
        assertEq(vesting.getClaimableVested(user), 0);

        vm.prank(user);
        vm.expectRevert(CommunityRoundVesting.NothingToClaim.selector);
        vesting.claimVested();

        vm.warp(scheduledTge);
        assertEq(vesting.getClaimableVested(user), 10 ether);

        vm.warp(scheduledTge + vesting.ROUND_1_CLIFF());
        assertEq(vesting.getClaimableVested(user), 10 ether);

        vm.warp(scheduledTge + vesting.ROUND_1_CLIFF() + vesting.ROUND_1_VESTING() / 2);
        assertEq(vesting.getClaimableVested(user), 55 ether);

        vm.warp(scheduledTge + vesting.ROUND_1_CLIFF() + vesting.ROUND_1_VESTING());
        assertEq(vesting.getClaimableVested(user), 100 ether);
    }

    function testStartVestingAtMay2420261200UtcAllowsClaimAfterTge() public {
        uint256 scheduledTge = 1_779_624_000;
        vm.warp(scheduledTge - 1);

        vesting.startVestingAt(scheduledTge);

        assertEq(vesting.vestingStarted(), true);
        assertEq(vesting.tgeTimestamp(), scheduledTge);
        assertEq(vesting.getScheduleStartTimestamp(user), scheduledTge);
        assertEq(vesting.getClaimableVested(user), 0);

        vm.prank(user);
        vm.expectRevert(CommunityRoundVesting.NothingToClaim.selector);
        vesting.claimVested();

        vm.warp(scheduledTge + 1);

        uint256 expectedTge = 10 ether;
        uint256 userBalanceBefore = kskd.balanceOf(user);

        assertEq(vesting.getClaimableVested(user), expectedTge);

        vm.prank(user);
        vesting.claimVested();

        assertEq(kskd.balanceOf(user), userBalanceBefore + expectedTge);
        assertEq(vesting.getClaimableVested(user), 0);

        (uint256 totalAmount, uint256 vestedAmount, uint256 claimedAmount) = vesting.getSchedule(user);
        assertEq(totalAmount, 100 ether);
        assertEq(vestedAmount, expectedTge);
        assertEq(claimedAmount, expectedTge);
    }

    function testStartVestingAtAllowsExactPastTimestamp() public {
        uint256 scheduledTge = 2_100_000_000;
        vm.warp(scheduledTge + 1 hours);

        vesting.startVestingAt(scheduledTge);

        assertEq(vesting.tgeTimestamp(), scheduledTge);
        assertEq(vesting.getScheduleStartTimestamp(user), scheduledTge);
        assertEq(vesting.getClaimableVested(user), 10 ether);
    }

    function testInvestorAddedAfterSchedulingBeforeTgeUsesScheduledStart() public {
        uint256 scheduledTge = 2_100_000_000;
        address pendingInvestor = address(0x2);

        vm.warp(scheduledTge - 2 hours);
        vesting.startVestingAt(scheduledTge);

        vm.warp(scheduledTge - 1 hours);
        vesting.createVesting(pendingInvestor, 50 ether);

        assertEq(vesting.getScheduleStartTimestamp(pendingInvestor), scheduledTge);
        assertEq(vesting.getClaimableVested(pendingInvestor), 0);

        vm.warp(scheduledTge);
        assertEq(vesting.getClaimableVested(pendingInvestor), 5 ether);
    }

    function testStartVestingAtRejectsZeroTimestamp() public {
        vm.expectRevert(CommunityRoundVesting.InvalidStartTimestamp.selector);
        vesting.startVestingAt(0);
    }

    function testBatchCreatedBeforeStartUsesSharedTgeStartTimestamp() public {
        CommunityRoundVesting freshVesting = new CommunityRoundVesting(kskd, admin);

        address[] memory beneficiaries = new address[](3);
        beneficiaries[0] = address(0x11);
        beneficiaries[1] = address(0x12);
        beneficiaries[2] = address(0x13);

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 100 ether;
        amounts[1] = 200 ether;
        amounts[2] = 300 ether;

        freshVesting.createVestingBatch(beneficiaries, amounts);

        for (uint256 i = 0; i < beneficiaries.length; i++) {
            assertEq(freshVesting.getScheduleStartTimestamp(beneficiaries[i]), 0);
        }

        kskd.mint(address(freshVesting), 601 ether);
        vm.warp(2_000_000_000);
        _startVestingNow(freshVesting);

        assertEq(freshVesting.tgeTimestamp(), 2_000_000_000);
        assertEq(freshVesting.getHolderCount(), 3);
        assertEq(freshVesting.totalVestingAmount(), 600 ether);

        for (uint256 i = 0; i < beneficiaries.length; i++) {
            assertEq(freshVesting.getScheduleStartTimestamp(beneficiaries[i]), freshVesting.tgeTimestamp());
            assertEq(freshVesting.getClaimableVested(beneficiaries[i]), amounts[i] / 10);
        }
    }

    function testLateBatchUsesSameNewStartTimestampForEveryInvestor() public {
        _startVestingNow(vesting);
        uint256 tgeTimestamp = vesting.tgeTimestamp();

        uint256 lateBatchTimestamp = tgeTimestamp + vesting.ROUND_1_CLIFF() + 100 days;
        vm.warp(lateBatchTimestamp);

        address[] memory beneficiaries = new address[](3);
        beneficiaries[0] = address(0x21);
        beneficiaries[1] = address(0x22);
        beneficiaries[2] = address(0x23);

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 100 ether;
        amounts[1] = 250 ether;
        amounts[2] = 400 ether;

        vesting.createVestingBatch(beneficiaries, amounts);

        assertEq(vesting.getScheduleStartTimestamp(user), tgeTimestamp);
        assertEq(vesting.getHolderCount(), 4);
        assertEq(vesting.totalVestingAmount(), 850 ether);

        for (uint256 i = 0; i < beneficiaries.length; i++) {
            assertEq(vesting.getScheduleStartTimestamp(beneficiaries[i]), lateBatchTimestamp);
            assertEq(vesting.getClaimableVested(beneficiaries[i]), amounts[i] / 10);
        }

        vm.warp(lateBatchTimestamp + vesting.ROUND_1_CLIFF() + 200 days);

        for (uint256 i = 0; i < beneficiaries.length; i++) {
            uint256 expected = amounts[i] / 10 + ((amounts[i] - amounts[i] / 10) * 200 days) / vesting.ROUND_1_VESTING();
            assertEq(vesting.getClaimableVested(beneficiaries[i]), expected);
        }
    }

    function testAdminRolesCanMoveToMultisigViaAccessControl() public {
        address multisig = address(0xA11CE);
        bytes32 defaultAdminRole = vesting.DEFAULT_ADMIN_ROLE();
        bytes32 adminRole = vesting.ADMIN_ROLE();

        vesting.grantRole(defaultAdminRole, multisig);
        vesting.grantRole(adminRole, multisig);
        vesting.revokeRole(adminRole, admin);
        vesting.revokeRole(defaultAdminRole, admin);

        assertTrue(vesting.hasRole(defaultAdminRole, multisig));
        assertTrue(vesting.hasRole(adminRole, multisig));
        assertFalse(vesting.hasRole(defaultAdminRole, admin));
        assertFalse(vesting.hasRole(adminRole, admin));

        vm.expectRevert();
        vesting.createVesting(address(0xB0B), 10 ether);

        vm.prank(multisig);
        vesting.createVesting(address(0xB0B), 10 ether);
    }

    function testMovedDefaultAdminCanWithdrawKskdAndOldAdminCannot() public {
        address multisig = address(0xA11CE);
        address receiver = address(0xCAFE);
        bytes32 defaultAdminRole = vesting.DEFAULT_ADMIN_ROLE();
        bytes32 adminRole = vesting.ADMIN_ROLE();

        vesting.grantRole(defaultAdminRole, multisig);
        vesting.grantRole(adminRole, multisig);
        vesting.revokeRole(adminRole, admin);
        vesting.revokeRole(defaultAdminRole, admin);

        vm.expectRevert();
        vesting.emergencyWithdrawKskd(receiver, 1 ether);

        vm.prank(multisig);
        vesting.emergencyWithdrawKskd(receiver, 1 ether);

        assertEq(kskd.balanceOf(receiver), 1 ether);
    }

    function testLateInvestorUsesOwnScheduleStart() public {
        _startVestingNow(vesting);
        uint256 tgeTimestamp = vesting.tgeTimestamp();

        vm.warp(tgeTimestamp + vesting.ROUND_1_CLIFF() + 100 days);

        address lateInvestor = address(0x2);
        vesting.createVesting(lateInvestor, 100 ether);

        assertEq(vesting.getScheduleStartTimestamp(lateInvestor), block.timestamp);
        assertEq(vesting.getClaimableVested(lateInvestor), 10 ether);

        vm.warp(block.timestamp + vesting.ROUND_1_CLIFF() + 200 days);
        uint256 expected = 10 ether + (90 ether * 200 days) / vesting.ROUND_1_VESTING();
        assertEq(vesting.getClaimableVested(lateInvestor), expected);
    }

    function testSeparateLateInvestorsGetSeparateStartsAndSchedules() public {
        _startVestingNow(vesting);
        uint256 tgeTimestamp = vesting.tgeTimestamp();

        address lateInvestorOne = address(0x31);
        address lateInvestorTwo = address(0x32);
        uint256 firstStart = tgeTimestamp + 30 days;
        uint256 secondStart = firstStart + 40 days;

        vm.warp(firstStart);
        vesting.createVesting(lateInvestorOne, 100 ether);

        vm.warp(secondStart);
        vesting.createVesting(lateInvestorTwo, 100 ether);

        assertEq(vesting.getScheduleStartTimestamp(lateInvestorOne), firstStart);
        assertEq(vesting.getScheduleStartTimestamp(lateInvestorTwo), secondStart);

        vm.warp(firstStart + vesting.ROUND_1_CLIFF() + 120 days);

        uint256 expectedOne = 10 ether + (90 ether * 120 days) / vesting.ROUND_1_VESTING();
        uint256 expectedTwo = 10 ether + (90 ether * 80 days) / vesting.ROUND_1_VESTING();

        assertEq(vesting.getClaimableVested(lateInvestorOne), expectedOne);
        assertEq(vesting.getClaimableVested(lateInvestorTwo), expectedTwo);
    }

    function testEmergencyWithdrawKskd() public {
        address receiver = address(0xCAFE);
        uint256 balanceBefore = kskd.balanceOf(address(vesting));

        vesting.emergencyWithdrawKskd(receiver, 10 ether);

        assertEq(kskd.balanceOf(receiver), 10 ether);
        assertEq(kskd.balanceOf(address(vesting)), balanceBefore - 10 ether);
    }

    function testEmergencyWithdrawKskdOnlyAdmin() public {
        vm.prank(address(0xB));
        vm.expectRevert();
        vesting.emergencyWithdrawKskd(address(0xCAFE), 10 ether);
    }

    function testEmergencyWithdrawCanUnderfundOutstandingObligations() public {
        _startVestingNow(vesting);
        uint256 obligationsBefore = vesting.getOutstandingKskdObligations();
        uint256 balanceBefore = kskd.balanceOf(address(vesting));
        address receiver = address(0xCAFE);

        vesting.emergencyWithdrawKskd(receiver, balanceBefore);

        assertEq(kskd.balanceOf(address(vesting)), 0);
        assertEq(kskd.balanceOf(receiver), balanceBefore);
        assertEq(vesting.getOutstandingKskdObligations(), obligationsBefore);

        vm.prank(user);
        vm.expectRevert();
        vesting.claimVested();
    }

    function testCreateVestingAfterStartRequiresFunding() public {
        CommunityRoundVesting freshVesting = new CommunityRoundVesting(kskd, admin);
        freshVesting.createVesting(user, 100 ether);
        kskd.mint(address(freshVesting), 101 ether);
        _startVestingNow(freshVesting);

        vm.expectRevert(
            abi.encodeWithSelector(CommunityRoundVesting.InsufficientFunding.selector, 102 ether, 101 ether)
        );
        freshVesting.createVesting(address(0x2), 1 ether);

        kskd.mint(address(freshVesting), 1 ether);
        freshVesting.createVesting(address(0x2), 1 ether);

        assertEq(freshVesting.getHolderCount(), 2);
        assertEq(freshVesting.getClaimableVested(address(0x2)), 0.1 ether);
    }

    function testCreateVestingRejectsInvalidInputs() public {
        vm.expectRevert(CommunityRoundVesting.ZeroAddress.selector);
        vesting.createVesting(address(0), 1 ether);

        vm.expectRevert(CommunityRoundVesting.ZeroAmount.selector);
        vesting.createVesting(address(0x2), 0);

        vm.expectRevert(CommunityRoundVesting.VestingAlreadyExists.selector);
        vesting.createVesting(user, 1 ether);
    }

    function testCreateVestingBatchRejectsInvalidInputs() public {
        CommunityRoundVesting freshVesting = new CommunityRoundVesting(kskd, admin);

        address[] memory beneficiaries = new address[](2);
        beneficiaries[0] = address(0x41);
        beneficiaries[1] = address(0x42);

        uint256[] memory shortAmounts = new uint256[](1);
        shortAmounts[0] = 1 ether;

        vm.expectRevert(bytes("Length mismatch"));
        freshVesting.createVestingBatch(beneficiaries, shortAmounts);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1 ether;
        amounts[1] = 1 ether;
        beneficiaries[1] = beneficiaries[0];

        vm.expectRevert(CommunityRoundVesting.VestingAlreadyExists.selector);
        freshVesting.createVestingBatch(beneficiaries, amounts);
    }

    function testStartVestingAtRequiresSchedules() public {
        CommunityRoundVesting freshVesting = new CommunityRoundVesting(kskd, admin);
        kskd.mint(address(freshVesting), 1_000 ether);

        vm.expectRevert(CommunityRoundVesting.NoVestingSchedules.selector);
        _startVestingNow(freshVesting);
    }

    function testStartVestingAtRequiresFundingBuffer() public {
        CommunityRoundVesting freshVesting = new CommunityRoundVesting(kskd, admin);
        freshVesting.createVesting(user, 100 ether);
        kskd.mint(address(freshVesting), 100 ether);

        vm.expectRevert(
            abi.encodeWithSelector(CommunityRoundVesting.InsufficientFunding.selector, 101 ether, 100 ether)
        );
        _startVestingNow(freshVesting);
    }

    function testClaimVestedBeforeStartReverts() public {
        vm.prank(user);
        vm.expectRevert(CommunityRoundVesting.VestingNotStarted.selector);
        vesting.claimVested();
    }

    function testClaimVestedAtCliffGetsOnlyTge() public {
        _startVestingNow(vesting);
        uint256 tgeTimestamp = vesting.tgeTimestamp();

        vm.warp(tgeTimestamp + vesting.ROUND_1_CLIFF());
        vm.prank(user);
        vesting.claimVested();

        assertEq(kskd.balanceOf(user), 10 ether);
    }

    function testCreateVestingOnlyAdmin() public {
        vm.prank(address(0xB));
        vm.expectRevert();
        vesting.createVesting(address(0xC), 10 ether);
    }

    function testClaimVestedBeforeCliffGetsTgeOnly() public {
        _startVestingNow(vesting);

        vm.prank(user);
        vesting.claimVested();
        assertEq(kskd.balanceOf(user), 10 ether);
    }

    function testClaimVestedNoScheduleReverts() public {
        _startVestingNow(vesting);

        vm.prank(address(0x77));
        vm.expectRevert(CommunityRoundVesting.NoVestingSchedule.selector);
        vesting.claimVested();
    }
}
