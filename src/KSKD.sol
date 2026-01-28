// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract KSKD is ERC20 {
    uint256 public constant TOTAL_SUPPLY = 1_000_000_000 ether;

    constructor(
        string memory name_,
        string memory symbol_,
        address emissionVault,
        address communityTreasury,
        address teamVesting,
        address ecosystemTreasury
    ) ERC20(name_, symbol_) {
        _mint(emissionVault, (TOTAL_SUPPLY * 39) / 100);       // 39%
        _mint(communityTreasury, (TOTAL_SUPPLY * 2326) / 10000); // 23.26%
        _mint(teamVesting, (TOTAL_SUPPLY * 125) / 1000);         // 12.5%
        _mint(ecosystemTreasury, (TOTAL_SUPPLY * 2524) / 10000); // 25.24% (was 17.74% + 7.5% from team reduction)
    }

    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }
}
