// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GrowthPool} from "../../src/pools/GrowthPool.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";

contract GrowthPoolTest is Test {
    ERC20Mintable internal kskd;
    MockGrowthStrategy internal strategy;
    MockCommunityReceiver internal receiver;
    address internal rewards = address(0x99);
    GrowthPool internal pool;
    uint256 internal budget = 1_000_000 ether;

    function setUp() public {
        kskd = new ERC20Mintable("KSKD", "K", 18);
        strategy = new MockGrowthStrategy();
        receiver = new MockCommunityReceiver(kskd);
        pool = new GrowthPool(kskd, address(strategy), rewards, address(receiver), budget);
        kskd.mint(address(pool), budget);
    }

    function testTriggerTGE() public {
        uint256 expected = (budget * pool.TGE_RELEASE_BPS()) / 10000;
        pool.triggerTGE();
        assertEq(receiver.lastAmount(), expected - (expected * strategy.milestoneTvlVsVestedBps()) / 10000);
        assertEq(kskd.balanceOf(rewards), (expected * strategy.milestoneTvlVsVestedBps()) / 10000);
        vm.expectRevert(GrowthPool.AlreadyReleased.selector);
        pool.triggerTGE();
    }

    function testMonthlyAndMilestone() public {
        vm.warp(block.timestamp + 31 days);
        pool.triggerMonthlyRelease(0);
        vm.expectRevert(GrowthPool.MonthNotReached.selector);
        pool.triggerMonthlyRelease(2);
        strategy.setTVL(10_000_000 * 1e8);
        pool.triggerMilestone(1);
        pool.triggerMilestone(2);
        pool.triggerMilestone(3);
        pool.triggerMilestone(4);
        vm.expectRevert(GrowthPool.AlreadyReleased.selector);
        pool.triggerMilestone(4);
    }

    function testMilestoneNotMetReverts() public {
        vm.expectRevert(GrowthPool.MilestoneNotMet.selector);
        pool.triggerMilestone(1);
    }

    function testMonthlyAlreadyReleasedReverts() public {
        vm.warp(block.timestamp + 31 days);
        pool.triggerMonthlyRelease(0);
        vm.expectRevert(GrowthPool.AlreadyReleased.selector);
        pool.triggerMonthlyRelease(0);
    }

    function testBudgetExhaustionReverts() public {
        vm.warp(block.timestamp + 31 days);
        uint8 max = pool.MAX_MONTHLY_RELEASES();
        for (uint8 i = 0; i < max; i++) {
            vm.warp(block.timestamp + 31 days);
            pool.triggerMonthlyRelease(i);
        }
        vm.expectRevert(GrowthPool.MaxMonthlyReleasesReached.selector);
        pool.triggerMonthlyRelease(max);
    }
}

contract MockGrowthStrategy {
    uint16 public split = 6000;
    uint256 public tvl;

    function milestoneTvlVsVestedBps() external view returns (uint16) {
        return split;
    }

    function getProtocolTVL() external view returns (uint256) {
        return tvl;
    }

    function setTVL(uint256 tvl_) external {
        tvl = tvl_;
    }
}

contract MockCommunityReceiver {
    ERC20Mintable public token;
    uint256 public lastAmount;

    constructor(ERC20Mintable token_) {
        token = token_;
    }

    function receiveMilestoneRewards(uint256 amount) external {
        lastAmount = amount;
        token.transferFrom(msg.sender, address(this), amount);
    }
}

