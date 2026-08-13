// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";

interface IBurnableKskd {
    function burn(uint256 amount) external;
}

contract SupplyAdjustmentV2 is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error ZeroAmount();
    error InsufficientBalance(address asset);
    error NotGuardian();

    event BuybackExecuted(address indexed asset, uint256 assetAmount, uint256 kskdBurned);
    event Rescued(address indexed token, address indexed to, uint256 amount);

    IBurnableKskd public immutable kskd;

    address public immutable guardian;

    constructor(address kskd_, address owner_, address guardian_) Ownable(owner_) {
        if (kskd_ == address(0) || guardian_ == address(0)) revert ZeroAddress();
        kskd = IBurnableKskd(kskd_);
        guardian = guardian_;
    }

    function rescueTo(address token, address to, uint256 amount) external nonReentrant {
        if (msg.sender != guardian) revert NotGuardian();
        if (to == address(0)) revert ZeroAddress();
        IERC20(token).safeTransfer(to, amount);
        emit Rescued(token, to, amount);
    }

    function buybackAndBurn(address asset, uint256 assetAmount, uint256 kskdAmount) external onlyOwner nonReentrant {
        if (asset == address(0)) revert ZeroAddress();
        if (assetAmount == 0 || kskdAmount == 0) revert ZeroAmount();
        if (IERC20(asset).balanceOf(address(this)) < assetAmount) revert InsufficientBalance(asset);

        IERC20(address(kskd)).safeTransferFrom(msg.sender, address(this), kskdAmount);
        kskd.burn(kskdAmount);
        IERC20(asset).safeTransfer(msg.sender, assetAmount);

        emit BuybackExecuted(asset, assetAmount, kskdAmount);
    }
}
