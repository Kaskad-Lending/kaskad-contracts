// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IPriceOracleSentinel} from "@aave-v3-origin/src/contracts/interfaces/IPriceOracleSentinel.sol";
import {KSKD} from "../KSKD.sol";
import {Basket4626} from "./Basket4626.sol";

/// @title SupplyAdjustment
/// @notice Permissionless buyback-and-burn mechanism for KSKD token
/// @dev Keeper-executed model: keeper provides KSKD, receives underlying assets
///      Keeper is incentivized by a discount (slippageBps) on oracle price
contract SupplyAdjustment is Initializable, Ownable, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============ State ============
    KSKD public KSKD_TOKEN;
    IAaveOracle public ORACLE;
    Basket4626 public BASKET;
    uint16 public slippageBps; // Discount keeper gets (100 = 1%)

    // ============ Constants ============
    uint16 public constant MIN_SLIPPAGE_BPS = 100; // 1%
    uint16 public constant MAX_SLIPPAGE_BPS = 500; // 5%
    uint16 public constant DEFAULT_SLIPPAGE_BPS = 200; // 2%

    // ============ Errors ============
    error ZeroAddress();
    error ZeroAmount();
    error SlippageOutOfBounds();
    error OraclePriceInvalid();
    error InsufficientBalance();
    error OracleSentinelCheckFailed();

    // ============ Events ============
    event SlippageUpdated(uint16 oldBps, uint16 newBps);
    event BuybackExecuted(
        address indexed keeper,
        address indexed asset,
        uint256 assetAmount,
        uint256 kskdBurned
    );
    event BasketRedeemed(uint256 sharesRedeemed, uint256 assetsReceived);

    constructor() Ownable(msg.sender) {}

    /// @notice Initialize contract (one-time)
    function initialize(
        KSKD kskd_,
        IAaveOracle oracle_,
        Basket4626 basket_,
        address admin_
    ) external initializer {
        if (address(kskd_) == address(0) || address(oracle_) == address(0))
            revert ZeroAddress();
        if (address(basket_) == address(0) || admin_ == address(0))
            revert ZeroAddress();

        KSKD_TOKEN = kskd_;
        ORACLE = oracle_;
        BASKET = basket_;
        slippageBps = DEFAULT_SLIPPAGE_BPS;

        _transferOwnership(admin_);
    }

    /// @notice Update slippage/discount tolerance (1-5% range)
    function setSlippage(uint16 newSlippageBps) external onlyOwner {
        if (
            newSlippageBps < MIN_SLIPPAGE_BPS ||
            newSlippageBps > MAX_SLIPPAGE_BPS
        ) revert SlippageOutOfBounds();
        emit SlippageUpdated(slippageBps, newSlippageBps);
        slippageBps = newSlippageBps;
    }

    /// @notice Redeem Basket shares to underlying tokens
    /// @dev Call this before executeAdjustment if contract holds Basket shares
    function redeemBasketShares() external nonReentrant whenNotPaused {
        uint256 shares = IERC20(address(BASKET)).balanceOf(address(this));
        if (shares == 0) return;

        (, uint256[] memory amounts) = BASKET.redeemProRata(
            shares,
            address(this)
        );

        uint256 totalAssets = 0;
        for (uint256 i = 0; i < amounts.length; i++) {
            totalAssets += amounts[i];
        }

        emit BasketRedeemed(shares, totalAssets);
    }

    // ============ Core Logic ============

    /// @notice Execute buyback: keeper provides KSKD, receives assets
    /// @param asset Asset to receive from contract
    /// @param assetAmount Amount of asset to receive
    /// @dev Keeper must have approved KSKD_TOKEN to this contract
    function executeAdjustment(
        address asset,
        uint256 assetAmount
    ) external nonReentrant whenNotPaused {
        if (asset == address(0)) revert ZeroAddress();
        if (assetAmount == 0) revert ZeroAmount();

        uint256 balance = IERC20(asset).balanceOf(address(this));
        if (balance < assetAmount) revert InsufficientBalance();

        uint256 requiredKskd = getRequiredKskd(asset, assetAmount);

        IERC20(address(KSKD_TOKEN)).safeTransferFrom(
            msg.sender,
            address(this),
            requiredKskd
        );
        KSKD_TOKEN.burn(requiredKskd);

        // 3. Send assets to keeper
        IERC20(asset).safeTransfer(msg.sender, assetAmount);

        emit BuybackExecuted(msg.sender, asset, assetAmount, requiredKskd);
    }

    /// @notice Calculate KSKD required to receive given assets
    /// @dev Applies discount (slippageBps) as keeper incentive
    function getRequiredKskd(
        address asset,
        uint256 assetAmount
    ) public view returns (uint256) {
        uint256 assetPrice = ORACLE.getAssetPrice(asset);
        uint256 kskdPrice = ORACLE.getAssetPrice(address(KSKD_TOKEN));

        IPoolAddressesProvider provider = ORACLE.ADDRESSES_PROVIDER();
        address sentinel = provider.getPriceOracleSentinel();
        if (
            sentinel != address(0) &&
            !IPriceOracleSentinel(sentinel).isBorrowAllowed()
        ) revert OracleSentinelCheckFailed();

        if (assetPrice == 0 || kskdPrice == 0) revert OraclePriceInvalid();

        uint8 assetDecimals = IERC20Metadata(asset).decimals();

        uint256 assetValueUsd = assetAmount * assetPrice;
        uint256 fairKskd = (assetValueUsd * 1e18) /
            (kskdPrice * (10 ** assetDecimals));

        uint256 requiredKskd = (fairKskd * (10000 - slippageBps)) / 10000;

        return requiredKskd;
    }

    // ============ Emergency Pause ============

    /// @notice Pause buyback operations
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Unpause operations
    function unpause() external onlyOwner {
        _unpause();
    }
}
