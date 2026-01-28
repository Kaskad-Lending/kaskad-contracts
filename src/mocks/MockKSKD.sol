// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {KSKD} from "../KSKD.sol";

/// @title MockKSKD
/// @notice KSKD with public mint for local testing only
contract MockKSKD is KSKD {
    constructor(
        string memory name_,
        string memory symbol_,
        address emissionVault,
        address communityTreasury,
        address teamVesting,
        address ecosystemTreasury
    ) KSKD(name_, symbol_, emissionVault, communityTreasury, teamVesting, ecosystemTreasury) {}

    /// @notice Mint tokens (for testing only)
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

