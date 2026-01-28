// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";

/// @title CommunityRoundVesting
/// @notice Vesting contract for Community Round 1 & 2 investors
/// @dev Also receives milestone rewards and distributes pro-rata to vesting holders
///
/// Round 1 (20% of supply): 10% TGE, 6-month cliff, 18-month linear
/// Round 2 (3.26% of supply): 20% TGE, 3-month cliff, 12-month linear
contract CommunityRoundVesting is Initializable, ReentrancyGuard, AccessControl {
    using SafeERC20 for IERC20;

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    bytes32 public constant GROWTH_POOL_ROLE = keccak256("GROWTH_POOL_ROLE");

    IERC20 public immutable kskd;
    uint256 public immutable tgeTimestamp;

    enum Round {
        ROUND_1, // 10% TGE, 6-month cliff, 18-month linear
        ROUND_2  // 20% TGE, 3-month cliff, 12-month linear
    }

    struct VestingSchedule {
        Round round;
        uint256 totalAmount;      // Total KSKD allocated
        uint256 claimedAmount;    // Already claimed
        uint256 milestoneBonus;   // Accumulated milestone rewards
        uint256 milestoneClaimed; // Milestone rewards already claimed
    }

    // Round parameters
    uint16 public constant ROUND_1_TGE_BPS = 1000;        // 10%
    uint256 public constant ROUND_1_CLIFF = 180 days;     // 6 months
    uint256 public constant ROUND_1_VESTING = 540 days;   // 18 months

    uint16 public constant ROUND_2_TGE_BPS = 2000;        // 20%
    uint256 public constant ROUND_2_CLIFF = 90 days;      // 3 months
    uint256 public constant ROUND_2_VESTING = 360 days;   // 12 months

    // State
    mapping(address => VestingSchedule) public schedules;
    address[] public vestingHolders;
    uint256 public totalVestingAmount; // Sum of all totalAmount (for pro-rata calc)

    // Events
    event VestingCreated(address indexed beneficiary, Round round, uint256 amount);
    event TokensClaimed(address indexed beneficiary, uint256 amount);
    event MilestoneReceived(uint256 totalAmount, uint256 holderCount);
    event MilestoneClaimed(address indexed beneficiary, uint256 amount);

    // Errors
    error ZeroAddress();
    error ZeroAmount();
    error VestingAlreadyExists();
    error NoVestingSchedule();
    error NothingToClaim();
    error CliffNotReached();

    constructor(IERC20 kskd_, address admin) {
        if (address(kskd_) == address(0) || admin == address(0)) revert ZeroAddress();
        
        kskd = kskd_;
        tgeTimestamp = block.timestamp;
        
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(ADMIN_ROLE, admin);
    }

    /// @notice Initialize with GrowthPool (one-time)
    function initialize(address growthPool) external initializer {
        if (growthPool == address(0)) revert ZeroAddress();
        _grantRole(GROWTH_POOL_ROLE, growthPool);
    }

    // ============ Admin Functions ============

    /// @notice Create vesting schedule for a beneficiary
    /// @param beneficiary Address receiving the vesting
    /// @param round Which community round (affects vesting terms)
    /// @param amount Total KSKD amount to vest
    function createVesting(
        address beneficiary,
        Round round,
        uint256 amount
    ) external onlyRole(ADMIN_ROLE) {
        if (beneficiary == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (schedules[beneficiary].totalAmount > 0) revert VestingAlreadyExists();

        schedules[beneficiary] = VestingSchedule({
            round: round,
            totalAmount: amount,
            claimedAmount: 0,
            milestoneBonus: 0,
            milestoneClaimed: 0
        });

        vestingHolders.push(beneficiary);
        totalVestingAmount += amount;

        emit VestingCreated(beneficiary, round, amount);
    }

    /// @notice Batch create vesting schedules
    function createVestingBatch(
        address[] calldata beneficiaries,
        Round[] calldata rounds,
        uint256[] calldata amounts
    ) external onlyRole(ADMIN_ROLE) {
        require(
            beneficiaries.length == rounds.length && 
            rounds.length == amounts.length,
            "Length mismatch"
        );

        for (uint256 i = 0; i < beneficiaries.length; i++) {
            address beneficiary = beneficiaries[i];
            if (beneficiary == address(0)) revert ZeroAddress();
            if (amounts[i] == 0) revert ZeroAmount();
            if (schedules[beneficiary].totalAmount > 0) revert VestingAlreadyExists();

            schedules[beneficiary] = VestingSchedule({
                round: rounds[i],
                totalAmount: amounts[i],
                claimedAmount: 0,
                milestoneBonus: 0,
                milestoneClaimed: 0
            });

            vestingHolders.push(beneficiary);
            totalVestingAmount += amounts[i];

            emit VestingCreated(beneficiary, rounds[i], amounts[i]);
        }
    }


    // ============ Milestone Distribution ============

    /// @notice Receive milestone rewards from GrowthPool
    /// @dev Distributes pro-rata to all vesting holders based on their totalAmount
    function receiveMilestoneRewards(uint256 amount) external onlyRole(GROWTH_POOL_ROLE) {
        if (amount == 0) revert ZeroAmount();
        if (totalVestingAmount == 0) revert ZeroAmount();

        kskd.safeTransferFrom(msg.sender, address(this), amount);

        // Distribute pro-rata to all holders
        uint256 holdersCount = vestingHolders.length;
        for (uint256 i = 0; i < holdersCount; i++) {
            address holder = vestingHolders[i];
            VestingSchedule storage schedule = schedules[holder];
            
            // Pro-rata share based on vesting amount
            uint256 share = (amount * schedule.totalAmount) / totalVestingAmount;
            schedule.milestoneBonus += share;
        }

        emit MilestoneReceived(amount, holdersCount);
    }

    // ============ Claim Functions ============

    /// @notice Claim vested tokens
    function claimVested() external nonReentrant {
        VestingSchedule storage schedule = schedules[msg.sender];
        if (schedule.totalAmount == 0) revert NoVestingSchedule();

        uint256 claimable = _vestedAmount(msg.sender) - schedule.claimedAmount;
        if (claimable == 0) revert NothingToClaim();

        schedule.claimedAmount += claimable;
        kskd.safeTransfer(msg.sender, claimable);

        emit TokensClaimed(msg.sender, claimable);
    }

    /// @notice Claim milestone bonus
    function claimMilestoneBonus() external nonReentrant {
        VestingSchedule storage schedule = schedules[msg.sender];
        if (schedule.totalAmount == 0) revert NoVestingSchedule();

        uint256 claimable = schedule.milestoneBonus - schedule.milestoneClaimed;
        if (claimable == 0) revert NothingToClaim();

        schedule.milestoneClaimed += claimable;
        kskd.safeTransfer(msg.sender, claimable);

        emit MilestoneClaimed(msg.sender, claimable);
    }

    /// @notice Claim both vested and milestone bonus
    function claimAll() external nonReentrant {
        VestingSchedule storage schedule = schedules[msg.sender];
        if (schedule.totalAmount == 0) revert NoVestingSchedule();

        uint256 vestedClaimable = _vestedAmount(msg.sender) - schedule.claimedAmount;
        uint256 milestoneClaimable = schedule.milestoneBonus - schedule.milestoneClaimed;
        uint256 total = vestedClaimable + milestoneClaimable;

        if (total == 0) revert NothingToClaim();

        if (vestedClaimable > 0) {
            schedule.claimedAmount += vestedClaimable;
            emit TokensClaimed(msg.sender, vestedClaimable);
        }

        if (milestoneClaimable > 0) {
            schedule.milestoneClaimed += milestoneClaimable;
            emit MilestoneClaimed(msg.sender, milestoneClaimable);
        }

        kskd.safeTransfer(msg.sender, total);
    }

    // ============ View Functions ============

    /// @notice Calculate vested amount for a beneficiary
    function _vestedAmount(address beneficiary) internal view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0) return 0;

        uint256 elapsed = block.timestamp - tgeTimestamp;

        // Get round parameters
        (uint16 tgeBps, uint256 cliff, uint256 vestingDuration) = _getRoundParams(schedule.round);

        // TGE amount (immediately available)
        uint256 tgeAmount = (schedule.totalAmount * tgeBps) / 10000;
        uint256 vestingAmount = schedule.totalAmount - tgeAmount;

        // Before cliff: only TGE
        if (elapsed < cliff) {
            return tgeAmount;
        }

        // After cliff: TGE + linear vesting
        uint256 vestedFromLinear;
        uint256 timeInVesting = elapsed - cliff;

        if (timeInVesting >= vestingDuration) {
            // Fully vested
            vestedFromLinear = vestingAmount;
        } else {
            // Partial vesting
            vestedFromLinear = (vestingAmount * timeInVesting) / vestingDuration;
        }

        return tgeAmount + vestedFromLinear;
    }

    function _getRoundParams(Round round) internal pure returns (uint16 tgeBps, uint256 cliff, uint256 vestingDuration) {
        if (round == Round.ROUND_1) {
            return (ROUND_1_TGE_BPS, ROUND_1_CLIFF, ROUND_1_VESTING);
        } else {
            return (ROUND_2_TGE_BPS, ROUND_2_CLIFF, ROUND_2_VESTING);
        }
    }

    /// @notice Get claimable vested amount
    function getClaimableVested(address beneficiary) external view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0) return 0;
        return _vestedAmount(beneficiary) - schedule.claimedAmount;
    }

    /// @notice Get claimable milestone bonus
    function getClaimableMilestone(address beneficiary) external view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        return schedule.milestoneBonus - schedule.milestoneClaimed;
    }

    /// @notice Get total claimable (vested + milestone)
    function getClaimableTotal(address beneficiary) external view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0) return 0;
        
        uint256 vestedClaimable = _vestedAmount(beneficiary) - schedule.claimedAmount;
        uint256 milestoneClaimable = schedule.milestoneBonus - schedule.milestoneClaimed;
        
        return vestedClaimable + milestoneClaimable;
    }

    /// @notice Get vesting schedule details
    function getSchedule(address beneficiary) external view returns (
        Round round,
        uint256 totalAmount,
        uint256 vestedAmount,
        uint256 claimedAmount,
        uint256 milestoneBonus,
        uint256 milestoneClaimed
    ) {
        VestingSchedule storage schedule = schedules[beneficiary];
        return (
            schedule.round,
            schedule.totalAmount,
            _vestedAmount(beneficiary),
            schedule.claimedAmount,
            schedule.milestoneBonus,
            schedule.milestoneClaimed
        );
    }

    /// @notice Get number of vesting holders
    function getHolderCount() external view returns (uint256) {
        return vestingHolders.length;
    }
}

