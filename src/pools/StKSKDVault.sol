// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";

contract StKSKDVault is ERC20, ReentrancyGuard, Pausable, Ownable2Step {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;

    struct Checkpoint {
        uint64 timestamp;
        uint192 value;
    }

    struct BalanceCheckpoint {
        uint64 timestamp;
        uint192 value;
        uint192 minValue;
    }

    struct BalanceHistory {
        BalanceCheckpoint[] checkpoints;
        mapping(uint256 => uint192[]) rangeMinByPower;
    }

    error ZeroAmount();
    error ZeroAddress();
    error Locked();
    error Unauthorized();

    event LockerUpdated(address indexed locker);
    event Staked(address indexed user, uint256 amount);
    event Unstaked(address indexed user, uint256 amount);
    event VotingLockUpdated(address indexed account, uint256 lockedShares, uint256 lockedUntil);

    IERC20 public immutable kskd;
    address public locker;

    mapping(address => uint64) public entryTime;
    mapping(address => uint256) public lockedUntil;
    mapping(address => uint256) public lockedShares;
    mapping(address => BalanceHistory) internal balanceHistories;
    mapping(address => Checkpoint[]) internal entryTimeCheckpoints;
    Checkpoint[] internal totalSupplyCheckpoints;

    constructor(IERC20 kskd_, string memory name_, string memory symbol_, address admin_)
        ERC20(name_, symbol_)
        Ownable(admin_)
    {
        if (address(kskd_) == address(0)) revert ZeroAddress();
        kskd = kskd_;
    }

    function setLocker(address locker_) external onlyOwner {
        if (locker_ == address(0)) revert ZeroAddress();
        locker = locker_;
        emit LockerUpdated(locker_);
    }

    function stake(uint256 amount) external nonReentrant whenNotPaused returns (uint256 shares) {
        if (amount == 0) revert ZeroAmount();

        kskd.safeTransferFrom(msg.sender, address(this), amount);

        uint256 oldShares = balanceOf(msg.sender);
        shares = amount;

        if (oldShares == 0) {
            entryTime[msg.sender] = block.timestamp.toUint64();
        } else {
            uint64 oldEntry = entryTime[msg.sender];
            uint64 newEntry =
                ((uint256(oldEntry) * oldShares + block.timestamp * shares) / (oldShares + shares)).toUint64();
            entryTime[msg.sender] = newEntry;
        }

        _mint(msg.sender, shares);
        emit Staked(msg.sender, amount);
    }

    function unstake(uint256 shares) external nonReentrant whenNotPaused returns (uint256 amount) {
        if (shares == 0) revert ZeroAmount();

        _clearExpiredLock(msg.sender);
        if (shares > balanceOf(msg.sender) - lockedBalanceOf(msg.sender)) revert Locked();

        uint256 oldShares = balanceOf(msg.sender);

        if (shares >= oldShares) {
            entryTime[msg.sender] = 0;
        } else {
            uint64 oldEntry = entryTime[msg.sender];
            uint64 elapsed = (block.timestamp - oldEntry).toUint64();
            uint64 timeLost = ((uint256(elapsed) * shares) / oldShares).toUint64();
            entryTime[msg.sender] = oldEntry + timeLost;
        }

        _burn(msg.sender, shares);

        amount = shares;
        kskd.safeTransfer(msg.sender, amount);
        emit Unstaked(msg.sender, amount);
    }

    function holdingDuration(address account) external view returns (uint256) {
        uint64 entry = entryTime[account];
        if (entry == 0) return 0;
        return block.timestamp - entry;
    }

    function holdingDurationAt(address account, uint256 timestamp) external view returns (uint256) {
        uint256 entry = _checkpointValueAt(entryTimeCheckpoints[account], timestamp);
        if (entry == 0 || entry > timestamp) return 0;
        return timestamp - entry;
    }

    function balanceAt(address account, uint256 timestamp) external view returns (uint256) {
        return _balanceValueAt(balanceHistories[account].checkpoints, timestamp);
    }

    function totalSupplyAt(uint256 timestamp) external view returns (uint256) {
        return _checkpointValueAt(totalSupplyCheckpoints, timestamp);
    }

    function minBalanceBetween(address account, uint256 startTimestamp, uint256 endTimestamp)
        external
        view
        returns (uint256 minBalance)
    {
        BalanceHistory storage history = balanceHistories[account];
        BalanceCheckpoint[] storage checkpoints = history.checkpoints;
        uint256 length = checkpoints.length;
        minBalance = _balanceValueAt(checkpoints, startTimestamp);
        if (length == 0 || endTimestamp <= startTimestamp) return minBalance;

        uint256 fromIndex = _firstCheckpointAfter(checkpoints, startTimestamp);
        uint256 toIndexPlusOne = _firstCheckpointAfter(checkpoints, endTimestamp);
        if (fromIndex >= toIndexPlusOne) return minBalance;

        uint256 rangeMin = _rangeMin(history, fromIndex, toIndexPlusOne - 1);
        if (rangeMin < minBalance) minBalance = rangeMin;
    }

    function lockForVoting(address account, uint256 untilTimestamp, uint256 shares) external {
        if (msg.sender != locker) revert Unauthorized();
        if (shares == 0) revert ZeroAmount();

        _clearExpiredLock(account);
        uint256 newLockedShares = lockedBalanceOf(account) + shares;
        if (newLockedShares > balanceOf(account)) revert Locked();

        lockedShares[account] = newLockedShares;
        if (untilTimestamp > lockedUntil[account]) lockedUntil[account] = untilTimestamp;
        emit VotingLockUpdated(account, lockedShares[account], lockedUntil[account]);
    }

    function canLockForVoting(address account, uint256 shares) external view returns (bool) {
        if (shares == 0) return false;
        return lockedBalanceOf(account) + shares <= balanceOf(account);
    }

    function lockedBalanceOf(address account) public view returns (uint256) {
        if (block.timestamp >= lockedUntil[account]) return 0;
        uint256 balance = balanceOf(account);
        uint256 locked = lockedShares[account];
        return locked > balance ? balance : locked;
    }

    function unlockedBalanceOf(address account) external view returns (uint256) {
        return balanceOf(account) - lockedBalanceOf(account);
    }

    function _update(address from, address to, uint256 amount) internal override {
        if (from != address(0) && to != address(0)) {
            _clearExpiredLock(from);
            if (amount > balanceOf(from) - lockedBalanceOf(from)) revert Locked();

            uint256 fromOldShares = balanceOf(from);

            if (amount >= fromOldShares) {
                entryTime[from] = 0;
            } else {
                uint64 oldEntry = entryTime[from];
                uint64 elapsed = (block.timestamp - oldEntry).toUint64();
                uint64 timeLost = ((uint256(elapsed) * amount) / fromOldShares).toUint64();
                entryTime[from] = oldEntry + timeLost;
            }

            uint256 toOldShares = balanceOf(to);
            if (toOldShares == 0 || entryTime[to] == 0) {
                entryTime[to] = block.timestamp.toUint64();
            } else {
                uint64 oldEntry = entryTime[to];
                entryTime[to] =
                    ((uint256(oldEntry) * toOldShares + block.timestamp * amount) / (toOldShares + amount)).toUint64();
            }
        }

        super._update(from, to, amount);

        if (from != address(0)) {
            _writeBalanceCheckpoint(balanceHistories[from], balanceOf(from));
            _writeCheckpoint(entryTimeCheckpoints[from], entryTime[from]);
        }
        if (to != address(0)) {
            _writeBalanceCheckpoint(balanceHistories[to], balanceOf(to));
            _writeCheckpoint(entryTimeCheckpoints[to], entryTime[to]);
        }
        _writeCheckpoint(totalSupplyCheckpoints, totalSupply());
    }

    function _clearExpiredLock(address account) internal {
        if (block.timestamp >= lockedUntil[account] && lockedShares[account] != 0) {
            lockedShares[account] = 0;
            lockedUntil[account] = 0;
            emit VotingLockUpdated(account, 0, 0);
        }
    }

    function _writeCheckpoint(Checkpoint[] storage checkpoints, uint256 value) internal {
        uint64 timestamp = block.timestamp.toUint64();
        uint192 castValue = value.toUint192();
        uint256 length = checkpoints.length;
        if (length != 0 && checkpoints[length - 1].timestamp == timestamp) {
            checkpoints[length - 1].value = castValue;
        } else {
            checkpoints.push(Checkpoint({timestamp: timestamp, value: castValue}));
        }
    }

    function _writeBalanceCheckpoint(BalanceHistory storage history, uint256 value) internal {
        BalanceCheckpoint[] storage checkpoints = history.checkpoints;
        uint64 timestamp = block.timestamp.toUint64();
        uint192 castValue = value.toUint192();
        uint256 length = checkpoints.length;
        if (length != 0 && checkpoints[length - 1].timestamp == timestamp) {
            BalanceCheckpoint storage checkpoint = checkpoints[length - 1];
            checkpoint.value = castValue;
            if (castValue < checkpoint.minValue) checkpoint.minValue = castValue;
            _writeBalanceRangeMins(history, length - 1);
        } else {
            checkpoints.push(BalanceCheckpoint({timestamp: timestamp, value: castValue, minValue: castValue}));
            _writeBalanceRangeMins(history, length);
        }
    }

    function _writeBalanceRangeMins(BalanceHistory storage history, uint256 index) internal {
        uint256 level;
        uint256 size = 1;
        while (size <= index + 1) {
            uint256 start = index + 1 - size;
            uint192 value;
            if (level == 0) {
                value = history.checkpoints[index].minValue;
            } else {
                uint256 half = size >> 1;
                uint192 left = history.rangeMinByPower[level - 1][start];
                uint192 right = history.rangeMinByPower[level - 1][start + half];
                value = left < right ? left : right;
            }
            _setRangeMin(history, level, start, value);
            ++level;
            size <<= 1;
        }
    }

    function _setRangeMin(BalanceHistory storage history, uint256 level, uint256 start, uint192 value) internal {
        uint192[] storage values = history.rangeMinByPower[level];
        if (values.length == start) {
            values.push(value);
        } else {
            values[start] = value;
        }
    }

    function _rangeMin(BalanceHistory storage history, uint256 fromIndex, uint256 toIndex)
        internal
        view
        returns (uint256)
    {
        uint256 length = toIndex - fromIndex + 1;
        uint256 level = _log2(length);
        uint256 size = 2 ** level;
        uint192 left = history.rangeMinByPower[level][fromIndex];
        uint192 right = history.rangeMinByPower[level][toIndex + 1 - size];
        return left < right ? left : right;
    }

    function _balanceValueAt(BalanceCheckpoint[] storage checkpoints, uint256 timestamp)
        internal
        view
        returns (uint256)
    {
        uint256 length = checkpoints.length;
        if (length == 0) return 0;
        if (timestamp < checkpoints[0].timestamp) return 0;
        if (checkpoints[length - 1].timestamp <= timestamp) return checkpoints[length - 1].value;

        uint256 low;
        uint256 high = length - 1;
        while (low < high) {
            uint256 mid = (low + high + 1) / 2;
            if (checkpoints[mid].timestamp <= timestamp) {
                low = mid;
            } else {
                high = mid - 1;
            }
        }
        return checkpoints[low].value;
    }

    function _checkpointValueAt(Checkpoint[] storage checkpoints, uint256 timestamp) internal view returns (uint256) {
        uint256 length = checkpoints.length;
        if (length == 0) return 0;
        if (timestamp < checkpoints[0].timestamp) return 0;
        if (checkpoints[length - 1].timestamp <= timestamp) return checkpoints[length - 1].value;

        uint256 low;
        uint256 high = length - 1;
        while (low < high) {
            uint256 mid = (low + high + 1) / 2;
            if (checkpoints[mid].timestamp <= timestamp) {
                low = mid;
            } else {
                high = mid - 1;
            }
        }
        return checkpoints[low].value;
    }

    function _firstCheckpointAfter(BalanceCheckpoint[] storage checkpoints, uint256 timestamp)
        internal
        view
        returns (uint256)
    {
        uint256 low;
        uint256 high = checkpoints.length;
        while (low < high) {
            uint256 mid = (low + high) / 2;
            if (checkpoints[mid].timestamp <= timestamp) {
                low = mid + 1;
            } else {
                high = mid;
            }
        }
        return low;
    }

    function _log2(uint256 value) internal pure returns (uint256 result) {
        while (value > 1) {
            value >>= 1;
            ++result;
        }
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }
}
