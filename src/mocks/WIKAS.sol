// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {WETH9} from "@aave-v3-origin/src/contracts/dependencies/weth/WETH9.sol";

contract WIKAS is WETH9 {
    constructor() {
        name = "WIKAS";
        symbol = "WIKAS";
    }
    
    /// @notice Mint tokens for testing (not in original WETH9)
    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }
}
