// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    ReentrancyGuard
} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {
    Initializable
} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {Basket4626} from "../utils/Basket4626.sol";
import {DecisionParams} from "../utils/DecisionParams.sol";
import {IDaoRevenueSplitter} from "../interfaces/IDaoRevenueSplitter.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";

contract DaoRevenueSplitter is
    Initializable,
    ReentrancyGuard,
    AccessControl,
    DecisionParams,
    IDaoRevenueSplitter
{
    using SafeERC20 for IERC20;

    Basket4626 public immutable basket;
    IKaskadStrategy public strategy;

    address public treasury;
    address public coreFundingWallet;
    address public supplyAdjustment;

    uint16 public cashflowToVotersBps;
    uint16 public coreFundingBps;

    constructor(
        Basket4626 basket_,
        address admin_,
        address treasury_,
        address coreFundingWallet_,
        address supplyAdjustment_,
        uint16 cashflowToVotersBps_,
        uint16 coreFundingBps_
    ) {
        if (address(basket_) == address(0)) revert ZeroAddress();
        if (admin_ == address(0) || treasury_ == address(0) || coreFundingWallet_ == address(0))
            revert ZeroAddress();
        if (supplyAdjustment_ == address(0)) revert ZeroAddress();

        basket = basket_;
        treasury = treasury_;
        coreFundingWallet = coreFundingWallet_;
        supplyAdjustment = supplyAdjustment_;

        _grantRole(DEFAULT_ADMIN_ROLE, admin_);

        _setCashflowToVotersBps(cashflowToVotersBps_);
        _setCoreFundingBps(coreFundingBps_);
    }

    /// @notice Initialize with strategy (one-time)
    function initialize(address strategy_) external initializer {
        if (strategy_ == address(0)) revert ZeroAddress();
        strategy = IKaskadStrategy(strategy_);
    }

    function _setCashflowToVotersBps(uint16 bps) internal {
        if (
            bps < DAO_TVL_INCENTIVES_SHARE_BPS_MIN ||
            bps > DAO_TVL_INCENTIVES_SHARE_BPS_MAX
        ) revert RangeOutOfBounds();
        cashflowToVotersBps = bps;
        emit CashflowToVotersUpdated(bps);
    }

    function _setCoreFundingBps(uint16 bps) internal {
        if (
            bps < DAO_KASPA_CORE_SHARE_BPS_MIN ||
            bps > DAO_KASPA_CORE_SHARE_BPS_MAX
        ) revert RangeOutOfBounds();
        coreFundingBps = bps;
        emit CoreFundingUpdated(bps);
    }

    function setCashflowToVotersBps(
        uint16 bps
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setCashflowToVotersBps(bps);
    }

    function setCoreFundingBps(uint16 bps) external onlyRole(DEFAULT_ADMIN_ROLE) {
        _setCoreFundingBps(bps);
    }

    function setCoreFundingWallet(
        address wallet
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (wallet == address(0)) revert ZeroAddress();
        coreFundingWallet = wallet;
        emit CoreFundingWalletUpdated(wallet);
    }

    function setTreasury(
        address treasury_
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (treasury_ == address(0)) revert ZeroAddress();
        treasury = treasury_;
        emit TreasuryUpdated(treasury_);
    }

    function setSupplyAdjustment(
        address supplyAdjustment_
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (supplyAdjustment_ == address(0)) revert ZeroAddress();
        supplyAdjustment = supplyAdjustment_;
        emit SupplyAdjustmentUpdated(supplyAdjustment_);
    }

    /// @notice Split incoming Basket tokens according to strategy parameters
    /// @param basketShares Amount of Basket tokens to split
    /// @param receiver Address to receive voter share (Basket tokens)
    function split(
        uint256 basketShares,
        address receiver
    ) external nonReentrant {
        if (basketShares == 0) revert ZeroAmount();
        if (receiver == address(0)) revert ZeroReceiver();
        if (address(strategy) == address(0)) revert ZeroAddress();

        IERC20(address(basket)).safeTransferFrom(
            msg.sender,
            address(this),
            basketShares
        );

        uint16 votersBps = strategy.cashflowToVotersBpsGov();
        uint16 buybackBps = strategy.supplyAdjustmentShareBpsGov();
        uint16 coreBps = strategy.coreFundingShareBpsGov();

        uint256 toVoters = (basketShares * votersBps) / 10_000;
        uint256 toBuyback = (basketShares * buybackBps) / 10_000;
        uint256 toCore = (basketShares * coreBps) / 10_000;
        uint256 toTreasury = basketShares - toVoters - toBuyback - toCore;

        // Transfer Basket tokens to voter (they can use it as they wish)
        if (toVoters > 0) {
            IERC20(address(basket)).safeTransfer(receiver, toVoters);
        }

        // Transfer to SupplyAdjustment for buyback & burn
        if (toBuyback > 0) {
            IERC20(address(basket)).safeTransfer(supplyAdjustment, toBuyback);
        }

        if (toTreasury > 0) {
            IERC20(address(basket)).safeTransfer(treasury, toTreasury);
        }

        if (toCore > 0) {
            IERC20(address(basket)).safeTransfer(coreFundingWallet, toCore);
        }

        emit SplitExecuted(basketShares, toVoters, toBuyback, toTreasury, toCore);
    }
}
