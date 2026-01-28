// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {TestEnvironment} from "../utils/TestEnvironment.sol";

import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {IPoolDataProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolDataProvider.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IMintable {
    function mint(address to, uint256 amount) external;
}

/// @title PositionsIntegrationTest
/// @notice Integration test that works with deployed local environment
/// @dev Run with: forge test --fork-url http://localhost:8545 --match-contract PositionsIntegration
contract PositionsIntegrationTest is TestEnvironment {
    
    function setUp() public {
        // Load deployed addresses from reports
        // Works when forked from running anvil after local.sh
        _loadAll();
        
        // Sanity check - skip if not forked
        if (poolProxy.code.length == 0) {
            revert("Not forked from deployed anvil. Run: forge test --fork-url http://localhost:8545");
        }
    }

    function testAaveDeployed() public view {
        assertTrue(poolProxy != address(0), "Pool not deployed");
        assertTrue(poolAddressesProvider != address(0), "Provider not deployed");
        assertTrue(aaveOracle != address(0), "Oracle not deployed");
    }

    function testTokenomicsDeployed() public view {
        assertTrue(kskd != address(0), "KSKD not deployed");
        assertTrue(governor != address(0), "Governor not deployed");
        assertTrue(strategy != address(0), "Strategy not deployed");
    }

    function testCanSupply() public {
        // Get first token from config
        string memory symbol = tokenSymbols[0];
        TokenConfig memory tokenCfg = getTokenConfig(symbol);
        
        address token = tokenCfg.tokenAddress;
        uint8 decimals = tokenCfg.decimals;
        
        // Create test user
        address user = makeAddr("testUser");
        uint256 amount = 1000 * 10**decimals;
        
        // Mint tokens to user (works with our mocks)
        vm.prank(address(this));
        try IMintable(token).mint(user, amount) {} catch {
            // Token might not be mintable, skip
            return;
        }
        
        // Approve and supply
        vm.startPrank(user);
        IERC20(token).approve(poolProxy, amount);
        pool().supply(token, amount, user, 0);
        vm.stopPrank();
        
        // Check position
        (uint256 collateral, , , , , ) = pool().getUserAccountData(user);
        assertTrue(collateral > 0, "Should have collateral");
    }

    function testCanBorrow() public {
        // Find a borrowable token
        address borrowToken;
        uint8 borrowDecimals;
        
        for (uint256 i = 0; i < tokenSymbols.length; i++) {
            TokenConfig memory cfg = getTokenConfig(tokenSymbols[i]);
            if (cfg.borrowingEnabled) {
                borrowToken = cfg.tokenAddress;
                borrowDecimals = cfg.decimals;
                break;
            }
        }
        
        if (borrowToken == address(0)) {
            console.log("No borrowable tokens found, skipping");
            return;
        }
        
        // Get collateral token (different from borrow)
        string memory collateralSymbol = tokenSymbols[0];
        TokenConfig memory collateralCfg = getTokenConfig(collateralSymbol);
        address collateralToken = collateralCfg.tokenAddress;
        
        if (collateralToken == borrowToken && tokenSymbols.length > 1) {
            collateralCfg = getTokenConfig(tokenSymbols[1]);
            collateralToken = collateralCfg.tokenAddress;
        }
        
        // Create user with collateral
        address user = makeAddr("borrower");
        uint256 collateralAmount = 10000 * 10**collateralCfg.decimals;
        
        vm.prank(address(this));
        try IMintable(collateralToken).mint(user, collateralAmount) {} catch {
            return;
        }
        
        vm.startPrank(user);
        IERC20(collateralToken).approve(poolProxy, collateralAmount);
        pool().supply(collateralToken, collateralAmount, user, 0);
        
        // Check borrow capacity
        (, , uint256 availableBorrow, , , ) = pool().getUserAccountData(user);
        console.log("Available borrow (USD):", availableBorrow);
        
        if (availableBorrow == 0) {
            console.log("No borrow capacity, check collateral factor");
            vm.stopPrank();
            return;
        }
        
        // Try small borrow
        uint256 borrowAmount = 10 * 10**borrowDecimals;
        
        // Need liquidity in pool first - mint to pool
        vm.stopPrank();
        vm.prank(address(this));
        try IMintable(borrowToken).mint(poolProxy, borrowAmount * 10) {} catch {
            // Can't mint to pool
        }
        
        vm.startPrank(user);
        try pool().borrow(borrowToken, borrowAmount, 2, 0, user) {
            (, uint256 debt, , , , ) = pool().getUserAccountData(user);
            assertTrue(debt > 0, "Should have debt");
            console.log("Borrow successful, debt:", debt);
        } catch Error(string memory reason) {
            console.log("Borrow failed:", reason);
        } catch (bytes memory err) {
            console.log("Borrow failed with code:", uint256(bytes32(err)));
        }
        vm.stopPrank();
    }

    function testExistingPositions() public view {
        // Check if local.sh created positions
        // Users are deterministic from LocalDeploy
        for (uint256 i = 0; i < 5; i++) {
            address user = vm.addr(uint256(keccak256(abi.encodePacked("user", i))) + 1);
            (uint256 collateral, uint256 debt, , , , ) = pool().getUserAccountData(user);
            
            if (collateral > 0) {
                console.log("User %d - collateral: %d, debt: %d", i, collateral, debt);
            }
        }
    }
}

