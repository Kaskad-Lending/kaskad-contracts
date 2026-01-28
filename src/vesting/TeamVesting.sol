// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

/// @title TeamVesting
/// @notice Vesting contract for team tokens (12.5% of total supply)
/// @dev Standard team vesting: 0% TGE, 9-month cliff, 35-month linear vesting
contract TeamVesting is ReentrancyGuard, AccessControl {
    using SafeERC20 for IERC20;

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");

    IERC20 public immutable KSKD;
    uint256 public immutable TGE_TIMESTAMP;
    
    // Vesting parameters
    uint256 public constant CLIFF = 274 days;       // 9-month cliff (~9 * 30.4 days)
    uint256 public constant VESTING_DURATION = 1065 days; // 35-month linear after cliff
    
    struct VestingSchedule {
        uint256 totalAmount;
        uint256 claimedAmount;
        bool revoked;  // If true, totalAmount is fully vested
    }
    
    mapping(address => VestingSchedule) public schedules;
    address[] public beneficiaries;
    uint256 public totalAllocated;
    
    // Events
    event VestingCreated(address indexed beneficiary, uint256 amount);
    event TokensClaimed(address indexed beneficiary, uint256 amount);
    event VestingRevoked(address indexed beneficiary, uint256 unvestedAmount);
    
    // Errors
    error ZeroAddress();
    error ZeroAmount();
    error VestingAlreadyExists();
    error NoVestingSchedule();
    error NothingToClaim();
    error CliffNotReached();
    error InsufficientBalance();
    
    constructor(IERC20 kskd_, address admin_) {
        if (address(kskd_) == address(0) || admin_ == address(0)) 
            revert ZeroAddress();
        
        KSKD = kskd_;
        TGE_TIMESTAMP = block.timestamp;
        
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
        _grantRole(ADMIN_ROLE, admin_);
    }
    
    // ============ Admin Functions ============
    
    /// @notice Create vesting schedule for a team member
    function createVesting(
        address beneficiary,
        uint256 amount
    ) external onlyRole(ADMIN_ROLE) {
        if (beneficiary == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (schedules[beneficiary].totalAmount > 0) revert VestingAlreadyExists();
        
        schedules[beneficiary] = VestingSchedule({
            totalAmount: amount,
            claimedAmount: 0,
            revoked: false
        });
        
        beneficiaries.push(beneficiary);
        totalAllocated += amount;
        
        emit VestingCreated(beneficiary, amount);
    }
    
    /// @notice Batch create vesting schedules
    function createVestingBatch(
        address[] calldata _beneficiaries,
        uint256[] calldata amounts
    ) external onlyRole(ADMIN_ROLE) {
        require(_beneficiaries.length == amounts.length, "Length mismatch");
        
        for (uint256 i = 0; i < _beneficiaries.length; i++) {
            address beneficiary = _beneficiaries[i];
            uint256 amount = amounts[i];
            
            if (beneficiary == address(0)) revert ZeroAddress();
            if (amount == 0) revert ZeroAmount();
            if (schedules[beneficiary].totalAmount > 0) revert VestingAlreadyExists();
            
            schedules[beneficiary] = VestingSchedule({
                totalAmount: amount,
                claimedAmount: 0,
                revoked: false
            });
            
            beneficiaries.push(beneficiary);
            totalAllocated += amount;
            
            emit VestingCreated(beneficiary, amount);
        }
    }
    
    /// @notice Revoke vesting (returns unvested tokens to admin)
    /// @dev Can only revoke unvested portion, already vested tokens stay with beneficiary
    function revokeVesting(address beneficiary) external onlyRole(ADMIN_ROLE) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0) revert NoVestingSchedule();
        
        uint256 vested = _vestedAmount(beneficiary);
        uint256 unvested = schedule.totalAmount - vested;
        
        if (unvested > 0) {
            schedule.totalAmount = vested;
            schedule.revoked = true;  // Mark as fully vested
            totalAllocated -= unvested;
            
            // Return unvested tokens to admin
            KSKD.safeTransfer(msg.sender, unvested);
            
            emit VestingRevoked(beneficiary, unvested);
        }
    }
    
    // ============ Claim Functions ============
    
    /// @notice Claim vested tokens
    function claim() external nonReentrant {
        VestingSchedule storage schedule = schedules[msg.sender];
        if (schedule.totalAmount == 0) revert NoVestingSchedule();
        
        uint256 vested = _vestedAmount(msg.sender);
        uint256 claimable = vested - schedule.claimedAmount;
        
        if (claimable == 0) revert NothingToClaim();
        
        schedule.claimedAmount += claimable;
        KSKD.safeTransfer(msg.sender, claimable);
        
        emit TokensClaimed(msg.sender, claimable);
    }
    
    // ============ View Functions ============
    
    /// @notice Get claimable amount for a beneficiary
    function getClaimable(address beneficiary) external view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0) return 0;
        return _vestedAmount(beneficiary) - schedule.claimedAmount;
    }
    
    /// @notice Get total vested amount for a beneficiary
    function getVested(address beneficiary) external view returns (uint256) {
        return _vestedAmount(beneficiary);
    }
    
    /// @notice Get vesting info for a beneficiary
    function getVestingInfo(address beneficiary) external view returns (
        uint256 total,
        uint256 vested,
        uint256 claimed,
        uint256 claimable
    ) {
        VestingSchedule storage schedule = schedules[beneficiary];
        total = schedule.totalAmount;
        vested = _vestedAmount(beneficiary);
        claimed = schedule.claimedAmount;
        claimable = vested > claimed ? vested - claimed : 0;
    }
    
    /// @notice Get all beneficiaries
    function getBeneficiaries() external view returns (address[] memory) {
        return beneficiaries;
    }
    
    /// @notice Get beneficiaries count
    function getBeneficiariesCount() external view returns (uint256) {
        return beneficiaries.length;
    }
    
    // ============ Internal ============
    
    function _vestedAmount(address beneficiary) internal view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0) return 0;
        
        // If revoked, entire remaining totalAmount is vested
        if (schedule.revoked) {
            return schedule.totalAmount;
        }
        
        uint256 elapsed = block.timestamp - TGE_TIMESTAMP;
        
        // Before cliff: nothing vested (0% TGE for team)
        if (elapsed < CLIFF) {
            return 0;
        }
        
        // After cliff: linear vesting
        uint256 timeInVesting = elapsed - CLIFF;
        
        if (timeInVesting >= VESTING_DURATION) {
            // Fully vested
            return schedule.totalAmount;
        }
        
        // Partial vesting
        return (schedule.totalAmount * timeInVesting) / VESTING_DURATION;
    }
}

