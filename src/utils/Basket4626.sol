// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Errors} from "./Errors.sol";

contract Basket4626 is ERC20, ReentrancyGuard, Pausable, AccessControl, Errors {
    using SafeERC20 for IERC20;

    IAaveOracle public oracle;
    address[] public tokens;
    mapping(address => uint8) public decimals;

    // FIX C-16: Virtual offset for inflation attack mitigation (OpenZeppelin v4.9+ pattern)
    // Virtual shares = 10^DECIMALS_OFFSET, Virtual assets = 1
    uint8 constant DECIMALS_OFFSET = 3;

    function _virtualShares() internal pure returns (uint256) {
        return 10 ** DECIMALS_OFFSET; // 1000
    }

    function _virtualAssets() internal pure returns (uint256) {
        return 1;
    }

    error NotAllowed();
    error LengthMismatch();
    error ZeroAmount();
    error BadToken();
    error AdminZero();

    constructor(
        string memory name_,
        string memory symbol_,
        address[] memory tokens_,
        IAaveOracle oracle_,
        address admin_
    ) ERC20(name_, symbol_) {
        if (address(oracle_) == address(0)) revert OracleZero();
        if (admin_ == address(0)) revert AdminZero();
        oracle = oracle_;

        _grantRole(DEFAULT_ADMIN_ROLE, admin_);

        uint256 n = tokens_.length;

        for (uint256 i; i < n; ++i) {
            address t = tokens_[i];
            if (t == address(0)) revert TokenZero();
            if (decimals[t] != 0) revert DuplicateToken();
            uint8 d = ERC20(t).decimals();
            decimals[t] = d;
            tokens.push(t);
        }
        // FIX C-16: Removed dead shares mint - using virtual offset instead
    }

    function allowToken(
        address t,
        bool allowed
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (decimals[t] == 0) {
            decimals[t] = ERC20(t).decimals();
        }

        if (!allowed) {
            decimals[t] = 0;
            return;
        }

        bool exists;
        for (uint256 i; i < tokens.length; ++i) {
            if (tokens[i] == t) {
                exists = true;
                break;
            }
        }
        if (!exists) {
            tokens.push(t);
        }
    }

    function tokensLength() external view returns (uint256) {
        return tokens.length;
    }

    function totalAssets() public view returns (uint256 v) {
        uint256 n = tokens.length;
        if (n == 0) return 0;

        uint256[] memory prices = oracle.getAssetsPrices(tokens);
        for (uint256 i; i < n; ++i) {
            address t = tokens[i];
            uint8 d = decimals[t];
            if (d == 0) continue;

            uint256 q = IERC20(t).balanceOf(address(this));
            if (q == 0) continue;
            if (prices[i] == 0) continue;

            unchecked {
                v += (q * prices[i]) / (10 ** d);
            }
        }
    }

    function convertToShares(uint256 assets) public view returns (uint256) {
        // FIX C-16: Virtual offset prevents inflation attack
        uint256 ts = totalSupply() + _virtualShares();
        uint256 ta = totalAssets() + _virtualAssets();
        return (assets * ts) / ta;
    }

    function convertToAssets(uint256 shares) public view returns (uint256) {
        // FIX C-16: Virtual offset prevents inflation attack
        uint256 ts = totalSupply() + _virtualShares();
        uint256 ta = totalAssets() + _virtualAssets();
        return (shares * ta) / ts;
    }

    function previewDepositBasket(
        address[] calldata tkns,
        uint256[] calldata amts
    ) public view returns (uint256 shares, uint256 assets) {
        if (tkns.length != amts.length) revert LengthMismatch();
        uint256 n = tkns.length;

        uint256[] memory prices = oracle.getAssetsPrices(tkns);
        for (uint256 i; i < n; ++i) {
            address t = tkns[i];
            uint8 d = decimals[t];
            if (d == 0) revert NotAllowed();
            assets += (amts[i] * prices[i]) / (10 ** d);
        }

        shares = convertToShares(assets);
    }

    function depositBasket(
        address[] calldata tkns,
        uint256[] calldata amts,
        address receiver
    ) external nonReentrant whenNotPaused returns (uint256 shares) {
        (uint256 s, , ) = _depositBasket(tkns, amts, receiver);
        return s;
    }

    function _depositBasket(
        address[] calldata tkns,
        uint256[] calldata amts,
        address receiver
    ) internal returns (uint256 shares, uint256 assets, uint256 n) {
        if (tkns.length != amts.length) revert LengthMismatch();
        n = tkns.length;
        if (n == 0) revert LengthMismatch();

        uint256 vBefore = totalAssets();
        uint256[] memory prices = oracle.getAssetsPrices(tkns);

        for (uint256 i; i < n; ++i) {
            address t = tkns[i];
            uint256 a = amts[i];
            if (a == 0) {
                continue;
            }

            uint8 d = decimals[t];
            if (d == 0) {
                revert NotAllowed();
            }

            uint256 balBefore = IERC20(t).balanceOf(address(this));
            IERC20(t).safeTransferFrom(msg.sender, address(this), a);
            uint256 got = IERC20(t).balanceOf(address(this)) - balBefore;
            if (got != a) revert BadToken();

            assets += (a * prices[i]) / (10 ** d);
        }

        if (assets == 0) revert ZeroAmount();

        // FIX C-16: Use virtual offset for share calculation
        uint256 ts = totalSupply() + _virtualShares();
        uint256 ta = vBefore + _virtualAssets();
        shares = (assets * ts) / ta;

        _mint(receiver, shares);
    }

    function redeemProRata(
        uint256 shares,
        address receiver
    )
        external
        nonReentrant
        whenNotPaused
        returns (address[] memory tkns, uint256[] memory amounts)
    {
        // Note: redeemProRata uses actual totalSupply (not virtual) because
        // user is burning real shares and should get proportional real assets
        uint256 ts = totalSupply();
        if (shares == 0 || shares > ts) revert ZeroAmount();

        _burn(msg.sender, shares);

        uint256 n = tokens.length;
        tkns = new address[](n);
        amounts = new uint256[](n);

        for (uint256 i; i < n; ++i) {
            address t = tokens[i];
            tkns[i] = t;

            if (decimals[t] == 0) {
                amounts[i] = 0;
                continue;
            }

            uint256 q = IERC20(t).balanceOf(address(this));
            if (q == 0) {
                amounts[i] = 0;
                continue;
            }

            // User gets proportional share of real assets
            uint256 out = (q * shares) / ts;
            if (out > 0) {
                IERC20(t).safeTransfer(receiver, out);
            }
            amounts[i] = out;
        }
    }

    function valueOf(address account) external view returns (uint256) {
        // Use virtual offset for consistent valuation
        uint256 ts = totalSupply() + _virtualShares();
        uint256 ta = totalAssets() + _virtualAssets();
        return (ta * balanceOf(account)) / ts;
    }

    // ============ Emergency Pause ============

    /// @notice Pause deposit/redeem operations
    function pause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _pause();
    }

    /// @notice Unpause operations
    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }
}
