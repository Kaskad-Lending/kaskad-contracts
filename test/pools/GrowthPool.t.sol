// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GrowthPool} from "../../src/pools/GrowthPool.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";

contract GrowthPoolTest is Test {
    ERC20Mintable internal kskd;
    MockGrowthStrategy internal strategy;
    MockTwapOracle internal twapOracle;
    MockCommunityReceiver internal receiver;
    MockEmissionManager internal mockEmissionManager;
    address internal rewards = address(0x99);
    GrowthPool internal pool;
    uint256 internal budget = 1_000_000 ether;

    function setUp() public {
        kskd = new ERC20Mintable("KSKD", "K", 18);
        strategy = new MockGrowthStrategy();
        twapOracle = new MockTwapOracle();
        receiver = new MockCommunityReceiver(kskd);
        mockEmissionManager = new MockEmissionManager();
        pool = new GrowthPool(
            kskd,
            address(strategy),
            address(twapOracle),
            rewards,
            address(receiver),
            address(mockEmissionManager),
            budget,
            block.timestamp,
            address(this)
        );
        kskd.mint(address(pool), budget);
    }

    function testReleaseRemainder() public {
        // Release TGE first
        pool.triggerTGE();

        // Release all 17 monthly releases
        for (uint8 i = 0; i < pool.MAX_MONTHLY_RELEASES(); i++) {
            vm.warp(block.timestamp + 31 days);
            pool.triggerMonthlyRelease(i);
        }

        uint256 released = pool.releasedTotal();
        uint256 remainder = budget - released;
        assertTrue(remainder > 0, "Should have remainder");

        // Non-owner can't call
        vm.prank(address(0xBEEF));
        vm.expectRevert();
        pool.releaseRemainder();

        // Owner can call
        pool.releaseRemainder();
        assertEq(pool.releasedTotal(), budget, "All budget should be released");
        assertEq(kskd.balanceOf(address(pool)), 0, "Pool should be empty");

        // Can't call again
        vm.expectRevert(GrowthPool.NothingToRelease.selector);
        pool.releaseRemainder();
    }

    function testReleaseRemainderRequiresAllMonths() public {
        // Only 1 month released — should revert
        vm.warp(block.timestamp + 31 days);
        pool.triggerMonthlyRelease(0);

        vm.expectRevert(GrowthPool.MonthlyReleasesNotComplete.selector);
        pool.releaseRemainder();
    }

    function testTriggerTGE() public {
        uint256 expected = (budget * pool.TGE_RELEASE_BPS()) / 10000;
        pool.triggerTGE();
        uint256 toTvl = (expected * strategy.milestoneTvlVsVestedBps()) / 10000;
        assertEq(receiver.lastAmount(), expected - toTvl);
        assertEq(kskd.balanceOf(rewards), toTvl);
        // FIX #23: verify EmissionManager was notified
        assertEq(
            mockEmissionManager.lastNotifiedAmount(),
            toTvl,
            "EmissionManager should be notified with TVL share"
        );
        vm.expectRevert(GrowthPool.AlreadyReleased.selector);
        pool.triggerTGE();
    }

    function testMonthlyAndMilestone() public {
        vm.warp(block.timestamp + 31 days);
        pool.triggerMonthlyRelease(0);
        vm.expectRevert(GrowthPool.MonthNotReached.selector);
        pool.triggerMonthlyRelease(2);

        // Set TWAP TVL high enough for milestones
        twapOracle.setTwapTVL(10_000_000 * 1e8);
        twapOracle.setHasHistory(true);

        pool.triggerMilestone(1);
        pool.triggerMilestone(2);
        pool.triggerMilestone(3);
        pool.triggerMilestone(4);
        vm.expectRevert(GrowthPool.AlreadyReleased.selector);
        pool.triggerMilestone(4);
    }

    function testMilestoneNotMetReverts() public {
        // No TWAP history = TwapNotReady
        vm.expectRevert(GrowthPool.TwapNotReady.selector);
        pool.triggerMilestone(1);

        // With history but low TVL = MilestoneNotMet
        twapOracle.setHasHistory(true);
        twapOracle.setTwapTVL(0);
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

    function getProtocolTVLCached() external view returns (uint256) {
        return tvl;
    }

    function setTVL(uint256 tvl_) external {
        tvl = tvl_;
    }
}

contract MockTwapOracle {
    uint256 public twapTvl;
    bool public hasHistory;

    function getTwapTVL() external view returns (uint256) {
        return twapTvl;
    }

    function hasTwapHistory() external view returns (bool) {
        return hasHistory;
    }

    function setTwapTVL(uint256 tvl_) external {
        twapTvl = tvl_;
    }

    function setHasHistory(bool has_) external {
        hasHistory = has_;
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

contract MockEmissionManager {
    uint256 public lastNotifiedAmount;

    function notifyGrowthPoolReward(uint256 amount) external {
        lastNotifiedAmount = amount;
    }
}
