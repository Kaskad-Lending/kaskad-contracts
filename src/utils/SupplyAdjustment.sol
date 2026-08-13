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

contract SupplyAdjustment is Initializable, Ownable, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    KSKD public KSKD_TOKEN;
    IAaveOracle public ORACLE;
    Basket4626 public BASKET;
    uint16 public slippageBps;

    uint16 public constant MIN_SLIPPAGE_BPS = 100;
    uint16 public constant MAX_SLIPPAGE_BPS = 500;
    uint16 public constant DEFAULT_SLIPPAGE_BPS = 200;

    error ZeroAddress();
    error ZeroAmount();
    error SlippageOutOfBounds();
    error OraclePriceInvalid();
    error InsufficientBalance();
    error OracleSentinelCheckFailed();

    event SlippageUpdated(uint16 oldBps, uint16 newBps);
    event BuybackExecuted(address indexed keeper, address indexed asset, uint256 assetAmount, uint256 kskdBurned);
    event BasketRedeemed(uint256 sharesRedeemed, uint256 assetsReceived);
    event OracleSet(address indexed oldOracle, address indexed newOracle);
    event BasketSet(address indexed oldBasket, address indexed newBasket);

    constructor() Ownable(msg.sender) {}

    function initialize(KSKD kskd_, IAaveOracle oracle_, Basket4626 basket_, address admin_) external initializer {
        if (address(kskd_) == address(0) || address(oracle_) == address(0)) {
            revert ZeroAddress();
        }
        if (address(basket_) == address(0) || admin_ == address(0)) {
            revert ZeroAddress();
        }

        KSKD_TOKEN = kskd_;
        ORACLE = oracle_;
        BASKET = basket_;
        slippageBps = DEFAULT_SLIPPAGE_BPS;

        _transferOwnership(admin_);
    }

    function setSlippage(uint16 newSlippageBps) external onlyOwner {
        if (newSlippageBps < MIN_SLIPPAGE_BPS || newSlippageBps > MAX_SLIPPAGE_BPS) revert SlippageOutOfBounds();
        emit SlippageUpdated(slippageBps, newSlippageBps);
        slippageBps = newSlippageBps;
    }

    function setOracle(address oracle_) external onlyOwner {
        if (oracle_ == address(0)) revert ZeroAddress();
        address oldOracle = address(ORACLE);
        ORACLE = IAaveOracle(oracle_);
        emit OracleSet(oldOracle, oracle_);
    }

    function setBasket(address basket_) external onlyOwner {
        if (basket_ == address(0)) revert ZeroAddress();
        address oldBasket = address(BASKET);
        BASKET = Basket4626(basket_);
        emit BasketSet(oldBasket, basket_);
    }

    function redeemBasketShares() external nonReentrant whenNotPaused {
        uint256 shares = IERC20(address(BASKET)).balanceOf(address(this));
        if (shares == 0) return;

        (, uint256[] memory amounts) = BASKET.redeemProRata(shares, address(this));

        uint256 totalAssets = 0;
        for (uint256 i = 0; i < amounts.length; i++) {
            totalAssets += amounts[i];
        }

        emit BasketRedeemed(shares, totalAssets);
    }

    function executeAdjustment(address asset, uint256 assetAmount) external nonReentrant whenNotPaused {
        if (asset == address(0)) revert ZeroAddress();
        if (assetAmount == 0) revert ZeroAmount();

        uint256 balance = IERC20(asset).balanceOf(address(this));
        if (balance < assetAmount) revert InsufficientBalance();

        uint256 requiredKskd = getRequiredKskd(asset, assetAmount);

        IERC20(address(KSKD_TOKEN)).safeTransferFrom(msg.sender, address(this), requiredKskd);
        KSKD_TOKEN.burn(requiredKskd);

        IERC20(asset).safeTransfer(msg.sender, assetAmount);

        emit BuybackExecuted(msg.sender, asset, assetAmount, requiredKskd);
    }

    function getRequiredKskd(address asset, uint256 assetAmount) public view returns (uint256) {
        uint256 assetPrice = ORACLE.getAssetPrice(asset);
        uint256 kskdPrice = ORACLE.getAssetPrice(address(KSKD_TOKEN));

        IPoolAddressesProvider provider = ORACLE.ADDRESSES_PROVIDER();
        address sentinel = provider.getPriceOracleSentinel();
        if (sentinel != address(0) && !IPriceOracleSentinel(sentinel).isBorrowAllowed()) {
            revert OracleSentinelCheckFailed();
        }

        if (assetPrice == 0 || kskdPrice == 0) revert OraclePriceInvalid();

        uint8 assetDecimals = IERC20Metadata(asset).decimals();

        uint256 assetValueUsd = assetAmount * assetPrice;
        uint256 fairKskd = (assetValueUsd * 1e18) / (kskdPrice * (10 ** assetDecimals));

        uint256 requiredKskd = (fairKskd * (10000 - slippageBps)) / 10000;

        return requiredKskd;
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }
}
