// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

contract CommunityRoundVesting is ReentrancyGuard, AccessControl {
    using SafeERC20 for IERC20;

    bytes32 public constant ADMIN_ROLE = keccak256("ADMIN_ROLE");
    uint256 public constant MIN_FUNDING_BUFFER = 1 ether;

    IERC20 public immutable kskd;
    uint256 public tgeTimestamp;
    bool public vestingStarted;

    struct VestingSchedule {
        uint256 totalAmount;
        uint256 claimedAmount;
    }

    uint16 public constant ROUND_1_TGE_BPS = 1000;
    uint256 public constant ROUND_1_CLIFF = 180 days;
    uint256 public constant ROUND_1_VESTING = 540 days;

    mapping(address => VestingSchedule) public schedules;
    mapping(address => uint256) public scheduleStartTimestamps;
    address[] public vestingHolders;
    uint256 public totalVestingAmount;
    uint256 public totalVestedClaimed;

    event VestingCreated(address indexed beneficiary, uint256 amount, uint256 startTimestamp);
    event VestingStarted(uint256 indexed tgeTimestamp, uint256 totalVestingAmount, uint256 balance);
    event TokensClaimed(address indexed beneficiary, uint256 amount);
    event EmergencyKskdWithdrawn(address indexed receiver, uint256 amount);

    error ZeroAddress();
    error ZeroAmount();
    error VestingAlreadyExists();
    error VestingAlreadyStarted();
    error VestingNotStarted();
    error NoVestingSchedules();
    error InsufficientFunding(uint256 requiredBalance, uint256 actualBalance);
    error NoVestingSchedule();
    error NothingToClaim();
    error RoleAdminChangeNotAllowed(bytes32 role);
    error InvalidStartTimestamp();

    constructor(IERC20 kskd_, address admin) {
        if (address(kskd_) == address(0) || admin == address(0)) {
            revert ZeroAddress();
        }

        kskd = kskd_;

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(ADMIN_ROLE, admin);
    }

    function setRoleAdmin(bytes32 role, bytes32 adminRole) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (role != ADMIN_ROLE) revert RoleAdminChangeNotAllowed(role);
        _setRoleAdmin(role, adminRole);
    }

    function startVestingAt(uint256 startTimestamp) external onlyRole(ADMIN_ROLE) {
        _startVesting(startTimestamp);
    }

    function _startVesting(uint256 startTimestamp) internal {
        if (vestingStarted) revert VestingAlreadyStarted();
        if (totalVestingAmount == 0 || vestingHolders.length == 0) revert NoVestingSchedules();
        if (startTimestamp == 0) revert InvalidStartTimestamp();

        uint256 balance = kskd.balanceOf(address(this));
        uint256 requiredBalance = totalVestingAmount + MIN_FUNDING_BUFFER;
        if (balance < requiredBalance) revert InsufficientFunding(requiredBalance, balance);

        vestingStarted = true;
        tgeTimestamp = startTimestamp;

        for (uint256 i = 0; i < vestingHolders.length; i++) {
            scheduleStartTimestamps[vestingHolders[i]] = tgeTimestamp;
        }

        emit VestingStarted(tgeTimestamp, totalVestingAmount, balance);
    }

    function createVesting(address beneficiary, uint256 amount) external onlyRole(ADMIN_ROLE) {
        _createVesting(beneficiary, amount);
    }

    function createVestingBatch(address[] calldata beneficiaries, uint256[] calldata amounts)
        external
        onlyRole(ADMIN_ROLE)
    {
        require(beneficiaries.length == amounts.length, "Length mismatch");

        for (uint256 i = 0; i < beneficiaries.length; i++) {
            _createVesting(beneficiaries[i], amounts[i]);
        }
    }

    function emergencyWithdrawKskd(address receiver, uint256 amount) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (receiver == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();

        kskd.safeTransfer(receiver, amount);
        emit EmergencyKskdWithdrawn(receiver, amount);
    }

    function claimVested() external nonReentrant {
        if (!vestingStarted) revert VestingNotStarted();
        VestingSchedule storage schedule = schedules[msg.sender];
        if (schedule.totalAmount == 0) revert NoVestingSchedule();

        uint256 claimable = _vestedAmount(msg.sender) - schedule.claimedAmount;
        if (claimable == 0) revert NothingToClaim();

        schedule.claimedAmount += claimable;
        totalVestedClaimed += claimable;
        kskd.safeTransfer(msg.sender, claimable);

        emit TokensClaimed(msg.sender, claimable);
    }

    function _vestedAmount(address beneficiary) internal view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        uint256 startTimestamp = scheduleStartTimestamps[beneficiary];
        if (schedule.totalAmount == 0 || !vestingStarted || startTimestamp == 0) return 0;
        if (block.timestamp < startTimestamp) return 0;

        uint256 elapsed = block.timestamp - startTimestamp;

        uint256 tgeAmount = (schedule.totalAmount * ROUND_1_TGE_BPS) / 10000;
        uint256 vestingAmount = schedule.totalAmount - tgeAmount;

        if (elapsed < ROUND_1_CLIFF) {
            return tgeAmount;
        }

        uint256 vestedFromLinear;
        uint256 timeInVesting = elapsed - ROUND_1_CLIFF;

        if (timeInVesting >= ROUND_1_VESTING) {
            vestedFromLinear = vestingAmount;
        } else {
            vestedFromLinear = (vestingAmount * timeInVesting) / ROUND_1_VESTING;
        }

        return tgeAmount + vestedFromLinear;
    }

    function _createVesting(address beneficiary, uint256 amount) internal {
        if (beneficiary == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (schedules[beneficiary].totalAmount > 0) revert VestingAlreadyExists();

        schedules[beneficiary] = VestingSchedule({totalAmount: amount, claimedAmount: 0});
        uint256 startTimestamp;
        if (vestingStarted) {
            startTimestamp = block.timestamp < tgeTimestamp ? tgeTimestamp : block.timestamp;
        }
        scheduleStartTimestamps[beneficiary] = startTimestamp;

        vestingHolders.push(beneficiary);
        totalVestingAmount += amount;

        if (vestingStarted) {
            _requireFunded();
        }

        emit VestingCreated(beneficiary, amount, startTimestamp);
    }

    function _requireFunded() internal view {
        uint256 requiredBalance = getOutstandingKskdObligations() + MIN_FUNDING_BUFFER;
        uint256 balance = kskd.balanceOf(address(this));
        if (balance < requiredBalance) revert InsufficientFunding(requiredBalance, balance);
    }

    function getClaimableVested(address beneficiary) external view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0) return 0;
        return _vestedAmount(beneficiary) - schedule.claimedAmount;
    }

    function getOutstandingKskdObligations() public view returns (uint256) {
        return totalVestingAmount - totalVestedClaimed;
    }

    function getSchedule(address beneficiary)
        external
        view
        returns (uint256 totalAmount, uint256 vestedAmount, uint256 claimedAmount)
    {
        VestingSchedule storage schedule = schedules[beneficiary];
        return (schedule.totalAmount, _vestedAmount(beneficiary), schedule.claimedAmount);
    }

    function getScheduleStartTimestamp(address beneficiary) external view returns (uint256) {
        return scheduleStartTimestamps[beneficiary];
    }

    function getHolderCount() external view returns (uint256) {
        return vestingHolders.length;
    }
}
