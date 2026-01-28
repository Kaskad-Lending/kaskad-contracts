// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {IUniswapV2Pair} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Pair.sol";
import {KSKD} from "../KSKD.sol";
import {Basket4626} from "./Basket4626.sol";

/// @title SupplyAdjustment
/// @notice Permissionless buyback-and-burn mechanism for KSKD token
/// @dev Uses UniswapV2 pairs directly with oracle-protected slippage
contract SupplyAdjustment is Initializable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============ Immutables ============
    KSKD public immutable KSKD_TOKEN;
    IAaveOracle public immutable ORACLE;
    Basket4626 public immutable BASKET;
    
    // ============ State ============
    address public admin; // Multisig for slippage adjustment
    uint16 public slippageBps; // Current slippage setting (100 = 1%)
    
    // Asset => UniV2 Pair (KSKD/asset)
    mapping(address => address) public assetPairs;
    address[] public supportedAssets;
    
    // ============ Constants ============
    uint16 public constant MIN_SLIPPAGE_BPS = 100;  // 1%
    uint16 public constant MAX_SLIPPAGE_BPS = 500;  // 5%
    uint16 public constant DEFAULT_SLIPPAGE_BPS = 200; // 2%
    uint16 public constant KEEPER_REWARD_BPS = 50;  // 0.5%
    
    // ============ Errors ============
    error ZeroAddress();
    error ZeroAmount();
    error SlippageOutOfBounds();
    error NotAdmin();
    error PairNotConfigured();
    error InsufficientOutput();
    error SwapFailed();
    
    // ============ Events ============
    event Initialized(address indexed admin, uint16 slippageBps);
    event SlippageUpdated(uint16 oldBps, uint16 newBps);
    event PairConfigured(address indexed asset, address indexed pair);
    event BuybackAndBurn(
        address indexed asset,
        uint256 assetAmount,
        uint256 kskdBought,
        uint256 kskdBurned,
        uint256 keeperReward
    );
    event AdjustmentExecuted(uint256 totalKskdBurned, uint256 assetsProcessed);
    event BasketRedeemed(uint256 sharesRedeemed, uint256 assetsReceived);

    // ============ Modifiers ============
    modifier onlyAdmin() {
        if (msg.sender != admin) revert NotAdmin();
        _;
    }

    constructor(KSKD kskd_, IAaveOracle oracle_, Basket4626 basket_) {
        if (address(kskd_) == address(0) || address(oracle_) == address(0)) 
            revert ZeroAddress();
        if (address(basket_) == address(0)) revert ZeroAddress();
        KSKD_TOKEN = kskd_;
        ORACLE = oracle_;
        BASKET = basket_;
    }

    /// @notice Initialize with admin (one-time)
    function initialize(address admin_) external initializer {
        if (admin_ == address(0)) revert ZeroAddress();
        admin = admin_;
        slippageBps = DEFAULT_SLIPPAGE_BPS;
        emit Initialized(admin_, DEFAULT_SLIPPAGE_BPS);
    }

    // ============ Admin Functions ============
    
    /// @notice Update slippage tolerance (1-5% range)
    function setSlippage(uint16 newSlippageBps) external onlyAdmin {
        if (newSlippageBps < MIN_SLIPPAGE_BPS || newSlippageBps > MAX_SLIPPAGE_BPS)
            revert SlippageOutOfBounds();
        emit SlippageUpdated(slippageBps, newSlippageBps);
        slippageBps = newSlippageBps;
    }
    
    /// @notice Configure UniV2 pair for an asset
    function configurePair(address asset, address pair) external onlyAdmin {
        if (asset == address(0) || pair == address(0)) revert ZeroAddress();
        
        // Verify pair contains KSKD and asset
        IUniswapV2Pair p = IUniswapV2Pair(pair);
        address t0 = p.token0();
        address t1 = p.token1();
        bool valid = (t0 == address(KSKD_TOKEN) && t1 == asset) ||
                     (t1 == address(KSKD_TOKEN) && t0 == asset);
        if (!valid) revert PairNotConfigured();
        
        if (assetPairs[asset] == address(0)) {
            supportedAssets.push(asset);
        }
        assetPairs[asset] = pair;
        emit PairConfigured(asset, pair);
    }
    
    // ============ Permissionless Buyback ============
    
    /// @notice Redeem Basket shares to underlying tokens
    /// @dev Call this before adjustSupply if contract holds Basket shares
    function redeemBasketShares() external nonReentrant {
        uint256 shares = IERC20(address(BASKET)).balanceOf(address(this));
        if (shares == 0) return;
        
        (address[] memory tokens, uint256[] memory amounts) = BASKET.redeemProRata(shares, address(this));
        
        uint256 totalAssets = 0;
        for (uint256 i = 0; i < amounts.length; i++) {
            totalAssets += amounts[i];
        }
        
        emit BasketRedeemed(shares, totalAssets);
    }
    
    /// @notice Execute buyback and burn for a specific asset
    /// @param asset The asset to swap for KSKD
    /// @param amount Amount of asset to swap (0 = use full balance)
    function adjustSupply(address asset, uint256 amount) external nonReentrant {
        address pair = assetPairs[asset];
        if (pair == address(0)) revert PairNotConfigured();
        
        uint256 assetBalance = IERC20(asset).balanceOf(address(this));
        uint256 swapAmount = amount == 0 ? assetBalance : amount;
        if (swapAmount == 0) revert ZeroAmount();
        if (swapAmount > assetBalance) swapAmount = assetBalance;
        
        uint256 kskdBought = _swapForKskd(asset, pair, swapAmount);
        
        // Calculate keeper reward and burn
        uint256 kskdBalance = IERC20(address(KSKD_TOKEN)).balanceOf(address(this));
        (uint256 toBurn, uint256 reward) = _calculateRewardAndBurn(kskdBalance);
        
        if (reward > 0) {
            IERC20(address(KSKD_TOKEN)).safeTransfer(msg.sender, reward);
        }
        if (toBurn > 0) {
            KSKD_TOKEN.burn(toBurn);
        }
        
        emit BuybackAndBurn(asset, swapAmount, kskdBought, toBurn, reward);
    }
    
    /// @notice Execute buyback and burn for all configured assets
    function adjustSupplyAll() external nonReentrant {
        uint256 totalBought = 0;
        uint256 assetsProcessed = 0;
        
        for (uint256 i = 0; i < supportedAssets.length; i++) {
            address asset = supportedAssets[i];
            address pair = assetPairs[asset];
            if (pair == address(0)) continue;
            
            uint256 balance = IERC20(asset).balanceOf(address(this));
            if (balance == 0) continue;
            
            uint256 kskdBought = _swapForKskd(asset, pair, balance);
            totalBought += kskdBought;
            assetsProcessed++;
        }
        
        // Calculate keeper reward and burn all accumulated KSKD
        uint256 kskdBalance = IERC20(address(KSKD_TOKEN)).balanceOf(address(this));
        (uint256 toBurn, uint256 reward) = _calculateRewardAndBurn(kskdBalance);
        
        if (reward > 0) {
            IERC20(address(KSKD_TOKEN)).safeTransfer(msg.sender, reward);
        }
        if (toBurn > 0) {
            KSKD_TOKEN.burn(toBurn);
        }
        
        emit AdjustmentExecuted(toBurn, assetsProcessed);
    }
    
    // ============ Internal ============
    
    /// @notice Calculate keeper reward (0.5%) and amount to burn
    function _calculateRewardAndBurn(uint256 kskdBalance) internal pure returns (uint256 toBurn, uint256 reward) {
        if (kskdBalance == 0) return (0, 0);
        reward = (kskdBalance * KEEPER_REWARD_BPS) / 10_000;
        toBurn = kskdBalance - reward;
    }
    
    function _swapForKskd(
        address asset,
        address pair,
        uint256 amountIn
    ) internal returns (uint256 amountOut) {
        amountOut = _calculateAmountOut(pair, amountIn);
        
        // Oracle price check for slippage protection
        uint256 minExpected = _getMinExpectedKskd(asset, amountIn);
        if (amountOut < minExpected) revert InsufficientOutput();
        
        _executeSwap(pair, amountIn, amountOut);
    }
    
    function _calculateAmountOut(
        address pair,
        uint256 amountIn
    ) internal view returns (uint256) {
        IUniswapV2Pair p = IUniswapV2Pair(pair);
        (uint112 reserve0, uint112 reserve1, ) = p.getReserves();
        
        bool isToken0Kskd = p.token0() == address(KSKD_TOKEN);
        (uint112 reserveIn, uint112 reserveOut) = isToken0Kskd 
            ? (reserve1, reserve0) 
            : (reserve0, reserve1);
        
        uint256 amountInWithFee = amountIn * 997;
        uint256 numerator = amountInWithFee * reserveOut;
        uint256 denominator = (reserveIn * 1000) + amountInWithFee;
        return numerator / denominator;
    }
    
    function _executeSwap(
        address pair,
        uint256 amountIn,
        uint256 amountOut
    ) internal {
        IUniswapV2Pair p = IUniswapV2Pair(pair);
        address asset = p.token0() == address(KSKD_TOKEN) ? p.token1() : p.token0();
        bool isToken0Kskd = p.token0() == address(KSKD_TOKEN);
        
        IERC20(asset).safeTransfer(pair, amountIn);
        
        (uint256 amount0Out, uint256 amount1Out) = isToken0Kskd
            ? (amountOut, uint256(0))
            : (uint256(0), amountOut);
        
        p.swap(amount0Out, amount1Out, address(this), "");
    }
    
    /// @notice Calculate minimum expected KSKD based on oracle price and slippage
    function _getMinExpectedKskd(
        address asset, 
        uint256 assetAmount
    ) internal view returns (uint256) {
        // Get prices from oracle (8 decimals)
        uint256 assetPrice = ORACLE.getAssetPrice(asset);
        uint256 kskdPrice = ORACLE.getAssetPrice(address(KSKD_TOKEN));
        
        if (assetPrice == 0 || kskdPrice == 0) return 0;
        
        // Get decimals
        uint8 assetDecimals = _getDecimals(asset);
        uint8 kskdDecimals = 18; // KSKD is 18 decimals
        
        // Calculate expected KSKD: (assetAmount * assetPrice) / kskdPrice
        // Adjust for decimals difference
        uint256 assetValueUsd = assetAmount * assetPrice; // in asset decimals * 1e8
        uint256 expectedKskd = (assetValueUsd * (10 ** kskdDecimals)) / 
                               (kskdPrice * (10 ** assetDecimals));
        
        // Apply slippage tolerance
        uint256 minExpected = (expectedKskd * (10000 - slippageBps)) / 10000;
        
        return minExpected;
    }
    
    function _getDecimals(address token) internal view returns (uint8) {
        // Most tokens implement decimals()
        try IERC20Metadata(token).decimals() returns (uint8 d) {
            return d;
        } catch {
            return 18;
        }
    }
    
    // ============ View Functions ============
    
    function getSupportedAssets() external view returns (address[] memory) {
        return supportedAssets;
    }
    
    function getExpectedKskd(
        address asset,
        uint256 assetAmount
    ) external view returns (uint256 expected, uint256 minAccepted) {
        address pair = assetPairs[asset];
        if (pair == address(0)) return (0, 0);
        
        IUniswapV2Pair p = IUniswapV2Pair(pair);
        (uint112 reserve0, uint112 reserve1, ) = p.getReserves();
        address token0 = p.token0();
        
        bool isToken0Kskd = token0 == address(KSKD_TOKEN);
        (uint112 reserveIn, uint112 reserveOut) = isToken0Kskd 
            ? (reserve1, reserve0) 
            : (reserve0, reserve1);
        
        uint256 amountInWithFee = assetAmount * 997;
        uint256 numerator = amountInWithFee * reserveOut;
        uint256 denominator = (reserveIn * 1000) + amountInWithFee;
        expected = numerator / denominator;
        
        minAccepted = _getMinExpectedKskd(asset, assetAmount);
    }
}

interface IERC20Metadata {
    function decimals() external view returns (uint8);
}
