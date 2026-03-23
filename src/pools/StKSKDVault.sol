// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    ReentrancyGuard
} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

contract StKSKDVault is ERC20, ReentrancyGuard, Pausable, Ownable {
    using SafeERC20 for IERC20;

    error ZeroAmount();
    error ZeroAddress();

    event Staked(address indexed user, uint256 amount);
    event Unstaked(address indexed user, uint256 amount);

    IERC20 public immutable kskd;

    /// @notice Weighted average entry timestamp (0 = never staked)
    mapping(address => uint64) public entryTime;

    constructor(
        IERC20 kskd_,
        string memory name_,
        string memory symbol_,
        address admin_
    ) ERC20(name_, symbol_) Ownable(admin_) {
        if (address(kskd_) == address(0)) revert ZeroAddress();
        kskd = kskd_;
    }

    /// @notice Stake KSKD tokens and receive stKSKD shares 1:1
    function stake(
        uint256 amount
    ) external nonReentrant whenNotPaused returns (uint256 shares) {
        if (amount == 0) revert ZeroAmount();

        kskd.safeTransferFrom(msg.sender, address(this), amount);

        uint256 oldShares = balanceOf(msg.sender);
        shares = amount; // 1:1

        // Weighted average entry time
        if (oldShares == 0) {
            entryTime[msg.sender] = uint64(block.timestamp);
        } else {
            uint64 oldEntry = entryTime[msg.sender];
            uint64 newEntry = uint64(
                (uint256(oldEntry) * oldShares + block.timestamp * shares) /
                    (oldShares + shares)
            );
            entryTime[msg.sender] = newEntry;
        }

        _mint(msg.sender, shares);
        emit Staked(msg.sender, amount);
    }

    /// @notice Unstake stKSKD shares and receive KSKD tokens 1:1
    function unstake(
        uint256 shares
    ) external nonReentrant whenNotPaused returns (uint256 amount) {
        if (shares == 0) revert ZeroAmount();

        uint256 oldShares = balanceOf(msg.sender);

        // Burn accumulated time proportionally
        if (shares >= oldShares) {
            // Full unstake — reset entry time
            entryTime[msg.sender] = 0;
        } else {
            // Partial unstake — shift entry time forward (lose accumulated time)
            uint64 oldEntry = entryTime[msg.sender];
            uint64 elapsed = uint64(block.timestamp) - oldEntry;
            uint64 timeLost = uint64((uint256(elapsed) * shares) / oldShares);
            entryTime[msg.sender] = oldEntry + timeLost;
        }

        _burn(msg.sender, shares);

        amount = shares; // 1:1
        kskd.safeTransfer(msg.sender, amount);
        emit Unstaked(msg.sender, amount);
    }

    /// @notice Holding duration in seconds (for voting power calculation)
    function holdingDuration(address account) external view returns (uint256) {
        uint64 entry = entryTime[account];
        if (entry == 0) return 0;
        return block.timestamp - entry;
    }

    /// @notice Override _update to handle entry time on transfers
    /// @dev FIX C-15 + time-boost fix: weighted average entryTime on receiver
    ///      Same formula as stake() — prevents gaming via large transfers
    ///      to accounts with small balance but old entryTime
    function _update(
        address from,
        address to,
        uint256 amount
    ) internal override {
        // Handle transfers (not mint/burn)
        if (from != address(0) && to != address(0)) {
            uint256 fromOldShares = balanceOf(from);

            // Sender loses time proportionally (unchanged)
            if (amount >= fromOldShares) {
                entryTime[from] = 0;
            } else {
                uint64 oldEntry = entryTime[from];
                uint64 elapsed = uint64(block.timestamp) - oldEntry;
                uint64 timeLost = uint64(
                    (uint256(elapsed) * amount) / fromOldShares
                );
                entryTime[from] = oldEntry + timeLost;
            }

            uint256 toOldShares = balanceOf(to);
            if (toOldShares == 0 || entryTime[to] == 0) {
                entryTime[to] = uint64(block.timestamp);
            } else {
                uint64 oldEntry = entryTime[to];
                entryTime[to] = uint64(
                    (uint256(oldEntry) *
                        toOldShares +
                        block.timestamp *
                        amount) / (toOldShares + amount)
                );
            }
        }

        super._update(from, to, amount);
    }

    // ============ Emergency Pause ============

    /// @notice Pause staking/unstaking operations
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Unpause operations
    function unpause() external onlyOwner {
        _unpause();
    }
}
