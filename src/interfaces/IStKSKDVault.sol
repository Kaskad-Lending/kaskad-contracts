// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IStKSKDVault {
    error ZeroAmount();
    error ZeroAddress();

    event Staked(address indexed user, uint256 amount);
    event Unstaked(address indexed user, uint256 amount);

    function stake(uint256 amount) external returns (uint256 shares);
    function unstake(uint256 shares) external returns (uint256 amount);
    function holdingDuration(address account) external view returns (uint256);
    function entryTime(address account) external view returns (uint64);
}
