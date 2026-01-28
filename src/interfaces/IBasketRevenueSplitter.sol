// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IBasketRevenueSplitter {
    error InvalidPercentSplit();
    function splitRevenue(IERC20[] calldata tokens) external;
}