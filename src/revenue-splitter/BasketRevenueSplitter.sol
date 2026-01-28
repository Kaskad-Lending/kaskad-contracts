// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {PercentageMath} from "@aave-v3-origin/src/contracts/protocol/libraries/math/PercentageMath.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Basket4626} from "../utils/Basket4626.sol";
import {IWETH} from "@aave-v3-origin/src/contracts/helpers/interfaces/IWETH.sol";
import {IBasketRevenueSplitter} from "../interfaces/IBasketRevenueSplitter.sol";

contract BasketRevenueSplitter is IBasketRevenueSplitter, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using PercentageMath for uint256;

    Basket4626 public immutable BASKET;
    address payable public immutable RECIPIENT_B;
    address public immutable RECEIVER;
    uint16 public immutable SPLIT_PERCENTAGE_RECIPIENT_A;

    IWETH public immutable WKAS;

    constructor(
        address basket_,
        address recipientB,
        uint16 splitPercentageRecipientA,
        address receiver,
        address weth_
    ) {
        if (
            splitPercentageRecipientA == 0 ||
            splitPercentageRecipientA >= PercentageMath.PERCENTAGE_FACTOR
        ) {
            revert InvalidPercentSplit();
        }
        BASKET = Basket4626(basket_);
        RECIPIENT_B = payable(recipientB);
        SPLIT_PERCENTAGE_RECIPIENT_A = splitPercentageRecipientA;
        RECEIVER = receiver;
        WKAS = IWETH(weth_);
    }

    function splitRevenue(IERC20[] calldata tokens) external nonReentrant {
        uint256 activeCount;
        for (uint8 x; x < tokens.length; ++x) {
            uint256 balance = address(this).balance;
            address tokenAddress = address(tokens[x]);
            if (tokenAddress == address(0)) {
                if (balance == 0) continue;
                tokenAddress = address(WKAS);
            } else {
                balance = tokens[x].balanceOf(address(this));
                if (balance == 0) continue;
            }
            uint256 amount_A = balance.percentMul(SPLIT_PERCENTAGE_RECIPIENT_A);
            if (amount_A > 0) {
                activeCount++;
            }
        }

        if (activeCount == 0) {
            return;
        }

        address[] memory depositTokens = new address[](activeCount);
        uint256[] memory depositAmounts = new uint256[](activeCount);
        uint256 idx;

        for (uint8 x; x < tokens.length; ++x) {
            uint256 balance = address(this).balance;
            address tokenAddress = address(tokens[x]);
            if (tokenAddress == address(0)) {
                if (balance == 0) {
                    continue;
                }
                WKAS.deposit{value: balance}();
                tokenAddress = address(WKAS);
            } else {
                balance = tokens[x].balanceOf(address(this));
                if (balance == 0) {
                    continue;
                }
            }

            uint256 amount_A = balance.percentMul(SPLIT_PERCENTAGE_RECIPIENT_A);
            uint256 amount_B = balance - amount_A;

            if (amount_A > 0) {
                depositTokens[idx] = tokenAddress;
                depositAmounts[idx] = amount_A;
                idx++;
                IERC20(tokenAddress).safeIncreaseAllowance(
                    address(BASKET),
                    amount_A
                );
            }
            if (amount_B > 0) {
                IERC20(tokenAddress).safeTransfer(RECIPIENT_B, amount_B);
            }
        }

        if (activeCount > 0) {
            BASKET.depositBasket(depositTokens, depositAmounts, RECEIVER);
        }
    }

    receive() external payable {}
}
