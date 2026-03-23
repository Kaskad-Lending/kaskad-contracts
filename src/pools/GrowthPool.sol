// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    ReentrancyGuard
} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";
import {IEmissionManager} from "../interfaces/IEmissionManager.sol";

interface ITVLProvider {
    function getProtocolTVL() external view returns (uint256);

    function cachedTVL() external view returns (uint256);

    function milestoneTvlVsVestedBps() external view returns (uint16);
}

interface ITwapOracle {
    function getTwapTVL() external view returns (uint256);

    function hasTwapHistory() external view returns (bool);
}

interface ICommunityRoundVesting {
    function receiveMilestoneRewards(uint256 amount) external;
}

/// @title GrowthPool
/// @notice Manages milestone incentives with permissionless triggers
/// @dev Budget seeded with up to 25% of community round proceeds
///
/// Distribution:
/// - TVL Participants share → KaskadRewardsController (adds to epoch emissions)
/// - Vested Holders share → CommunityRoundVesting (pro-rata to investors)
/// - Split determined by Strategy.milestoneTvlVsVestedBps()
contract GrowthPool is ReentrancyGuard, Ownable, EpochConfig {
    using SafeERC20 for IERC20;

    IERC20 public immutable kskd;
    ITVLProvider public immutable strategy;
    ITwapOracle public immutable twapOracle;
    address public immutable rewardsController;
    ICommunityRoundVesting public immutable communityVesting;
    IEmissionManager public immutable emissionManager;
    uint256 public immutable totalBudget;

    uint256 public releasedTotal;

    // ============ Release Rates (basis points of totalBudget) ============
    uint16 public constant TGE_RELEASE_BPS = 570; // 5.7%
    uint16 public constant MONTHLY_RELEASE_BPS = 400; // 4%
    uint8 public constant MAX_MONTHLY_RELEASES = 17;

    // ============ TVL Milestone Thresholds (8 decimals, USD) ============
    uint256 public constant TVL_LEVEL_1 = 1_000_000 * 1e8; // $1M
    uint256 public constant TVL_LEVEL_2 = 3_000_000 * 1e8; // $3M
    uint256 public constant TVL_LEVEL_3 = 5_000_000 * 1e8; // $5M
    uint256 public constant TVL_LEVEL_4 = 10_000_000 * 1e8; // $10M
    uint256 public constant TVL_LEVEL_5 = 20_000_000 * 1e8; // $20M
    uint256 public constant TVL_LEVEL_6 = 50_000_000 * 1e8; // $50M
    uint256 public constant TVL_LEVEL_7 = 100_000_000 * 1e8; // $100M

    // Milestone release rates (basis points)
    uint16 public constant MILESTONE_SMALL_BPS = 140; // 1.4% for levels 1-3
    uint16 public constant MILESTONE_LARGE_BPS = 280; // 2.8% for levels 4-7

    // ============ State ============
    bool public tgeReleased;
    mapping(uint256 => bool) public monthlyReleased; // month => released
    mapping(uint8 => bool) public milestoneReleased; // level (1-7) => released

    // ============ Errors ============
    error ZeroAddress();
    error AlreadyReleased();
    error InvalidAmount();
    error MilestoneNotMet();
    error MonthNotReached();
    error MaxMonthlyReleasesReached();
    error InvalidMilestoneLevel();
    error InsufficientBudget();
    error TwapNotReady();
    error MonthlyReleasesNotComplete();
    error NothingToRelease();

    // ============ Events ============
    event TGEReleased(uint256 amount, uint256 toTvl, uint256 toVested);
    event MonthlyReleased(
        uint256 indexed month,
        uint256 amount,
        uint256 toTvl,
        uint256 toVested
    );
    event MilestoneTriggered(
        uint8 indexed level,
        uint256 tvl,
        uint256 amount,
        uint256 toTvl,
        uint256 toVested
    );
    event RemainderReleased(uint256 amount, uint256 toTvl, uint256 toVested);

    constructor(
        IERC20 kskd_,
        address strategy_,
        address activityTracker_,
        address rewardsController_,
        address communityVesting_,
        address emissionManager_,
        uint256 totalBudget_,
        uint256 epochStartTimestamp,
        address owner_
    ) EpochConfig(epochStartTimestamp) Ownable(owner_) {
        if (
            address(kskd_) == address(0) ||
            strategy_ == address(0) ||
            activityTracker_ == address(0) ||
            rewardsController_ == address(0) ||
            communityVesting_ == address(0) ||
            emissionManager_ == address(0)
        ) {
            revert ZeroAddress();
        }
        if (totalBudget_ == 0) {
            revert InvalidAmount();
        }

        kskd = kskd_;
        strategy = ITVLProvider(strategy_);
        twapOracle = ITwapOracle(activityTracker_);
        rewardsController = rewardsController_;
        communityVesting = ICommunityRoundVesting(communityVesting_);
        emissionManager = IEmissionManager(emissionManager_);
        totalBudget = totalBudget_;

        // Approve for CommunityVesting transferFrom (milestone rewards)
        kskd_.approve(communityVesting_, type(uint256).max);
    }

    // ============ Permissionless Triggers ============

    /// @notice Trigger TGE release (5.7% one-time)
    function triggerTGE() external nonReentrant {
        if (tgeReleased) revert AlreadyReleased();

        uint256 amount = (totalBudget * TGE_RELEASE_BPS) / 10000;
        if (releasedTotal + amount > totalBudget) revert InsufficientBudget();

        tgeReleased = true;
        releasedTotal += amount;

        (uint256 toTvl, uint256 toVested) = _distribute(amount);
        emit TGEReleased(amount, toTvl, toVested);
    }

    /// @notice Trigger monthly release (4% per month, up to 17 months)
    /// @param month The month number (0-indexed from TGE)
    function triggerMonthlyRelease(uint256 month) external nonReentrant {
        if (month >= MAX_MONTHLY_RELEASES) revert MaxMonthlyReleasesReached();
        if (monthlyReleased[month]) revert AlreadyReleased();

        uint256 currentMonth = current(); // current epoch = current month
        if (month > currentMonth) revert MonthNotReached();

        uint256 amount = (totalBudget * MONTHLY_RELEASE_BPS) / 10000;
        if (releasedTotal + amount > totalBudget) revert InsufficientBudget();

        monthlyReleased[month] = true;
        releasedTotal += amount;

        (uint256 toTvl, uint256 toVested) = _distribute(amount);
        emit MonthlyReleased(month, amount, toTvl, toVested);
    }

    /// @notice Trigger TVL milestone release
    /// @param level Milestone level (1-7)
    /// @dev Uses TWAP TVL to prevent flash loan manipulation
    function triggerMilestone(uint8 level) external nonReentrant {
        if (level == 0 || level > 7) revert InvalidMilestoneLevel();
        if (milestoneReleased[level]) revert AlreadyReleased();

        // Use TWAP TVL for flash loan protection
        if (!twapOracle.hasTwapHistory()) revert TwapNotReady();
        uint256 twapTVL = twapOracle.getTwapTVL();
        uint256 threshold = _getMilestoneThreshold(level);

        if (twapTVL < threshold) revert MilestoneNotMet();

        // Check all previous milestones are released
        for (uint8 i = 1; i < level; i++) {
            if (!milestoneReleased[i]) revert MilestoneNotMet();
        }

        uint16 releaseBps = level <= 3
            ? MILESTONE_SMALL_BPS
            : MILESTONE_LARGE_BPS;
        uint256 amount = (totalBudget * releaseBps) / 10000;

        if (releasedTotal + amount > totalBudget) revert InsufficientBudget();

        milestoneReleased[level] = true;
        releasedTotal += amount;

        (uint256 toTvl, uint256 toVested) = _distribute(amount);
        emit MilestoneTriggered(level, twapTVL, amount, toTvl, toVested);
    }

    /// @notice Release remaining budget after all monthly releases are done
    /// @dev Only callable by owner (teamMultisig). Prerequisite: all 17 monthly releases.
    ///      FIX for Issue #22: prevents 10.9% of budget from being locked forever.
    function releaseRemainder() external nonReentrant onlyOwner {
        // Require all 17 monthly releases to be done
        for (uint256 i = 0; i < MAX_MONTHLY_RELEASES; i++) {
            if (!monthlyReleased[i]) revert MonthlyReleasesNotComplete();
        }

        uint256 remainder = totalBudget - releasedTotal;
        if (remainder == 0) revert NothingToRelease();

        releasedTotal = totalBudget;

        (uint256 toTvl, uint256 toVested) = _distribute(remainder);
        emit RemainderReleased(remainder, toTvl, toVested);
    }

    // ============ Internal ============

    /// @notice Distribute amount between TVL participants and Vested holders
    /// @return toTvl Amount sent to RewardsController
    /// @return toVested Amount sent to CommunityRoundVesting
    function _distribute(
        uint256 amount
    ) internal returns (uint256 toTvl, uint256 toVested) {
        // Get split from Strategy (TVL share in basis points)
        uint16 tvlShareBps = strategy.milestoneTvlVsVestedBps();

        toTvl = (amount * tvlShareBps) / 10000;
        toVested = amount - toTvl;

        // Send TVL share to RewardsController (adds to epoch emissions pool)
        if (toTvl > 0) {
            kskd.safeTransfer(rewardsController, toTvl);
            // FIX Issue #23: Notify EmissionManager to update emissionPerSecond
            emissionManager.notifyGrowthPoolReward(toTvl);
        }

        // Send Vested share to CommunityRoundVesting (pro-rata to investors)
        if (toVested > 0) {
            communityVesting.receiveMilestoneRewards(toVested);
        }
    }

    // ============ View Functions ============

    function _getMilestoneThreshold(
        uint8 level
    ) internal pure returns (uint256) {
        if (level == 1) return TVL_LEVEL_1;
        if (level == 2) return TVL_LEVEL_2;
        if (level == 3) return TVL_LEVEL_3;
        if (level == 4) return TVL_LEVEL_4;
        if (level == 5) return TVL_LEVEL_5;
        if (level == 6) return TVL_LEVEL_6;
        if (level == 7) return TVL_LEVEL_7;
        return type(uint256).max;
    }

    function getMilestoneThreshold(
        uint8 level
    ) external pure returns (uint256) {
        return _getMilestoneThreshold(level);
    }

    function availableBalance() external view returns (uint256) {
        return kskd.balanceOf(address(this));
    }

    function remainingBudget() external view returns (uint256) {
        return totalBudget - releasedTotal;
    }

    function canTriggerMilestone(uint8 level) external view returns (bool) {
        if (level == 0 || level > 7) return false;
        if (milestoneReleased[level]) return false;

        for (uint8 i = 1; i < level; i++) {
            if (!milestoneReleased[i]) return false;
        }

        uint256 currentTVL = strategy.cachedTVL();
        return currentTVL >= _getMilestoneThreshold(level);
    }

    function canTriggerMonthly(uint256 month) external view returns (bool) {
        if (month >= MAX_MONTHLY_RELEASES) return false;
        if (monthlyReleased[month]) return false;
        return month <= current();
    }
}
