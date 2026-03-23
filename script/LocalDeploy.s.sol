// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {
    IAaveOracle
} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {
    IPoolAddressesProvider
} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {
    DataTypes
} from "@aave-v3-origin/src/contracts/protocol/libraries/types/DataTypes.sol";
import {
    IAaveIncentivesController
} from "@aave-v3-origin/src/contracts/interfaces/IAaveIncentivesController.sol";
import {
    IncentivizedERC20
} from "@aave-v3-origin/src/contracts/protocol/tokenization/base/IncentivizedERC20.sol";
import {
    IUniswapV2Factory
} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Factory.sol";
import {
    IUniswapV2Router02
} from "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";
import {
    IUniswapV2Pair
} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Pair.sol";

import {Environment} from "./utils/Environment.sol";
import {UniswapV2Deployer} from "./utils/UniswapV2Deployer.sol";
import {CoingeckoFFI} from "./utils/CoingeckoFFI.sol";
import {MockPriceOracle} from "../src/mocks/MockPriceOracle.sol";

import {KSKD} from "../src/KSKD.sol";
import {KaskadGovernor} from "../src/dao/KaskadGovernor.sol";
import {DecisionParams} from "../src/utils/DecisionParams.sol";
import {KaskadStrategy} from "../src/dao/KaskadStrategy.sol";
import {IKaskadStrategy} from "../src/interfaces/IKaskadStrategy.sol";
import {KaskadRewardsController} from "../src/KaskadRewardsController.sol";
import {SupplyAdjustment} from "../src/utils/SupplyAdjustment.sol";
import {StKSKDVault} from "../src/pools/StKSKDVault.sol";
import {EmissionManager} from "../src/dao/EmissionManager.sol";

interface IMintable {
    function mint(address to, uint256 amount) external;
}

/// @title LocalDeploy
/// @notice Complete local deployment script with positions and epochs
/// @dev Inherits Environment for config and UniswapV2Deployer for DEX
contract LocalDeploy is Environment, UniswapV2Deployer, CoingeckoFFI {
    // ============ Config ============
    uint256 constant NUM_USERS = 5;
    uint256 constant EPOCH_DURATION = 30 days;
    uint256 constant NUM_EPOCHS_TO_SIMULATE = 3;

    // Stochastic model params (pigeons with market reaction)
    uint256 constant BASE_SUPPLY_USD = 500 * 1e8; // $500 base (reduced to fit supply caps)
    uint256 constant SUPPLY_VARIANCE_PCT = 50; // ±50% variance
    uint256 constant BORROW_RATIO_BASE = 45; // 45% avg LTV for higher utilization
    uint256 constant BORROW_RATIO_VARIANCE = 15; // ±15% variance

    // Liquidity pool config
    uint256 constant KSKD_LIQUIDITY = 1_000_000 ether; // 1M KSKD per pool

    // ============ State ============
    IUniswapV2Factory public factory;
    IUniswapV2Router02 public router;

    address[] public users;
    uint256[] public userKeys;
    address public deployer;
    uint256 public deployerKey;

    // Loaded from reports
    address public poolProxy;
    address public poolAddressesProvider;
    address public oracle;
    address public kskd;
    address public governor;
    address public strategy;
    address public rewardsController;
    address public stKskdVault;
    address public supplyAdjustment;
    address public emissionManager;
    address public weth;

    // Mock price oracle for setting prices
    MockPriceOracle public mockPriceOracle;

    // Snapshot IDs for frontend (uint for reliable serialization)
    uint256 public snapshotReady;
    uint256 public snapshotPositions;
    uint256 public snapshotEpochs;

    // ============ Modular Entry Points ============
    // Each can be called separately from local.sh to ensure proper timestamp handling

    /// @notice Phase 1: Setup rewards (prices, connect, configure)
    function runSetupRewards() external {
        deployerKey = vm.envUint("DEPLOYER_KEY");
        deployer = vm.addr(deployerKey);
        _loadDeployedContracts();

        vm.startBroadcast(deployerKey);
        _setupPrices();
        _connectRewardsToAave();
        _configureRewardDistribution();
        vm.stopBroadcast();

        console.log("=== Setup Rewards Complete ===");
    }

    /// @notice Phase 2: Deploy UniswapV2 and create KSKD pairs
    function runDeployUniswap() external {
        deployerKey = vm.envUint("DEPLOYER_KEY");
        deployer = vm.addr(deployerKey);
        _loadDeployedContracts();

        vm.startBroadcast(deployerKey);
        _deployUniswapV2();
        _createKskdPairs();
        vm.stopBroadcast();

        console.log("=== Deploy Uniswap Complete ===");
    }

    /// @notice Phase 3: Create user positions (advances time by 1 epoch first)
    function runCreatePositions() external {
        deployerKey = vm.envUint("DEPLOYER_KEY");
        deployer = vm.addr(deployerKey);
        _loadDeployedContracts();
        _setupUsers();

        // Advance time by 1 epoch BEFORE creating positions
        // This ensures currentEpoch > 0 so snapshots can be created
        vm.startBroadcast(deployerKey);
        _advanceTime(EPOCH_DURATION);
        _createPositions();
        vm.stopBroadcast();

        console.log("=== Create Positions Complete ===");
    }

    /// @notice Phase 4: Simulate epochs with time advancement
    function runSimulateEpochs() external {
        deployerKey = vm.envUint("DEPLOYER_KEY");
        deployer = vm.addr(deployerKey);
        _loadDeployedContracts();
        _setupUsers();

        vm.startBroadcast(deployerKey);
        _simulateEpochs();
        vm.stopBroadcast();

        console.log("=== Simulate Epochs Complete ===");
    }

    /// @notice Phase 5: Write deployment report
    function runWriteReport() external {
        deployerKey = vm.envUint("DEPLOYER_KEY");
        deployer = vm.addr(deployerKey);
        _loadDeployedContracts();

        snapshotReady = snapshotCounter++;
        snapshotPositions = snapshotCounter++;
        snapshotEpochs = snapshotCounter++;

        _saveReport();
        console.log("=== Write Report Complete ===");
    }

    /// @notice Full run (legacy) - available but calls modular functions
    function run() external {
        deployerKey = vm.envUint("DEPLOYER_KEY");
        deployer = vm.addr(deployerKey);
        _loadDeployedContracts();
        _setupUsers();

        // Phase 1: Setup rewards
        vm.startBroadcast(deployerKey);
        _setupPrices();
        _connectRewardsToAave();
        _configureRewardDistribution();
        vm.stopBroadcast();

        // Phase 2: Deploy UniswapV2 (separate broadcast for timestamp isolation)
        vm.startBroadcast(deployerKey);
        _deployUniswapV2();
        _createKskdPairs();
        vm.stopBroadcast();

        // Snapshot: Protocol ready
        snapshotReady = _createSnapshot("ready");
        console.log("Snapshot 'ready':", snapshotReady);

        // Phase 3: Create positions (with time advance)
        vm.startBroadcast(deployerKey);
        _advanceTime(EPOCH_DURATION);
        _createPositions();
        vm.stopBroadcast();
        console.log("Positions done");

        // Phase 4: Simulate epochs
        vm.startBroadcast(deployerKey);
        _simulateEpochs();
        vm.stopBroadcast();
        console.log("Epochs done");

        // Phase 5: Write report
        snapshotReady = snapshotCounter++;
        snapshotPositions = snapshotCounter++;
        snapshotEpochs = snapshotCounter++;
        _saveReport();

        console.log("\n=== Local Deploy Complete ===");
        console.log("Users with positions:", NUM_USERS);
        console.log("Epochs simulated:", NUM_EPOCHS_TO_SIMULATE);
    }

    uint256 private snapshotCounter = 0;

    /// @notice Create Anvil snapshot via RPC
    function _createSnapshot(string memory name) internal returns (uint256) {
        console.log("Creating snapshot:", name);

        // Call evm_snapshot RPC (works outside broadcast)
        vm.rpc("evm_snapshot", "[]");

        // Use simple counter for snapshot ID (Anvil returns sequential IDs starting from 0)
        uint256 id = snapshotCounter;
        snapshotCounter++;

        console.log("Created snapshot", name, "id:", id);
        return id;
    }

    // ============ Setup ============

    function _loadDeployedContracts() internal {
        string memory marketReport = vm.readFile(
            "reports/local-market-deployment.json"
        );
        poolProxy = vm.parseJsonAddress(marketReport, ".poolProxy");
        poolAddressesProvider = vm.parseJsonAddress(
            marketReport,
            ".poolAddressesProvider"
        );

        string memory tokenomicsReport = vm.readFile(
            "reports/local-kaskad-tokenomics.json"
        );
        kskd = vm.parseJsonAddress(tokenomicsReport, ".kskd");
        governor = vm.parseJsonAddress(tokenomicsReport, ".governor");
        strategy = vm.parseJsonAddress(tokenomicsReport, ".strategy");
        rewardsController = vm.parseJsonAddress(
            tokenomicsReport,
            ".rewardsController"
        );
        stKskdVault = vm.parseJsonAddress(tokenomicsReport, ".stKskdVault");
        supplyAdjustment = vm.parseJsonAddress(
            tokenomicsReport,
            ".supplyAdjustment"
        );
        emissionManager = vm.parseJsonAddress(
            tokenomicsReport,
            ".emissionManager"
        );

        oracle = IPoolAddressesProvider(poolAddressesProvider).getPriceOracle();

        // Get WETH from config
        weth = getTokenConfig("WETH").tokenAddress;

        // Get mock price oracle from config
        mockPriceOracle = MockPriceOracle(getPriceOracle());

        console.log("Pool:", poolProxy);
        console.log("KSKD:", kskd);
        console.log("Governor:", governor);
        console.log("MockPriceOracle:", address(mockPriceOracle));
    }

    function _setupPrices() internal {
        console.log("\n--- Setting up prices ---");

        if (address(mockPriceOracle) == address(0)) {
            console.log("MockPriceOracle not found, skipping");
            return;
        }

        string[] memory symbols = getTokenSymbols();

        for (uint256 i = 0; i < symbols.length; i++) {
            TokenConfig memory tokenConfig = getTokenConfig(symbols[i]);
            if (tokenConfig.tokenAddress == address(0)) continue;

            uint256 price = _getFallbackPrice(tokenConfig.tokenAddress);

            if (price > 0) {
                mockPriceOracle.setPrice(tokenConfig.tokenAddress, price);
                console.log("  Price for", symbols[i], price / 1e8);
            }
        }
    }

    function _connectRewardsToAave() internal {
        console.log("\n--- Connecting KaskadRewardsController to Aave ---");

        if (rewardsController == address(0)) {
            console.log("RewardsController not found, skipping");
            return;
        }

        IPool pool = IPool(poolProxy);
        string[] memory symbols = getTokenSymbols();

        for (uint256 i = 0; i < symbols.length; i++) {
            TokenConfig memory tokenConfig = getTokenConfig(symbols[i]);
            if (tokenConfig.tokenAddress == address(0)) continue;

            DataTypes.ReserveDataLegacy memory data = pool.getReserveData(
                tokenConfig.tokenAddress
            );

            if (data.aTokenAddress != address(0)) {
                IncentivizedERC20(data.aTokenAddress).setIncentivesController(
                    IAaveIncentivesController(rewardsController)
                );
                console.log("  aToken connected:", symbols[i]);
            }

            if (data.variableDebtTokenAddress != address(0)) {
                IncentivizedERC20(data.variableDebtTokenAddress)
                    .setIncentivesController(
                        IAaveIncentivesController(rewardsController)
                    );
                console.log("  debtToken connected:", symbols[i]);
            }
        }

        console.log("Aave incentives connected to KaskadRewardsController");
    }

    function _configureRewardDistribution() internal {
        console.log("\n--- Configuring reward distribution ---");

        if (emissionManager == address(0)) {
            console.log("EmissionManager not found, skipping");
            return;
        }

        IPool pool = IPool(poolProxy);
        string[] memory symbols = getTokenSymbols();

        address[] memory supplierBuf = new address[](symbols.length);
        address[] memory borrowerBuf = new address[](symbols.length);
        uint256 sCount = 0;
        uint256 bCount = 0;

        for (uint256 i = 0; i < symbols.length; i++) {
            TokenConfig memory tokenConfig = getTokenConfig(symbols[i]);
            if (tokenConfig.tokenAddress == address(0)) continue;

            DataTypes.ReserveDataLegacy memory data = pool.getReserveData(
                tokenConfig.tokenAddress
            );

            if (data.aTokenAddress != address(0)) {
                supplierBuf[sCount++] = data.aTokenAddress;
            }
            if (data.variableDebtTokenAddress != address(0)) {
                borrowerBuf[bCount++] = data.variableDebtTokenAddress;
            }
        }

        address[] memory supplierAssets = new address[](sCount);
        for (uint256 i = 0; i < sCount; i++) {
            supplierAssets[i] = supplierBuf[i];
        }
        address[] memory borrowerAssets = new address[](bCount);
        for (uint256 i = 0; i < bCount; i++) {
            borrowerAssets[i] = borrowerBuf[i];
        }

        if (sCount + bCount > 0) {
            EmissionManager(emissionManager).configureAssets(
                supplierAssets,
                borrowerAssets
            );
            console.log("  Configured supplier:", sCount);
            console.log("  Configured borrower:", bCount);

            // FIX C-18: Grant DISTRIBUTOR_ROLE to deployer, then distribute
            EmissionManager(emissionManager).grantRole(
                EmissionManager(emissionManager).DISTRIBUTOR_ROLE(),
                deployer
            );
            EmissionManager(emissionManager).maybeDistributeEpoch(0);
            console.log("  Distributed epoch 0 emission to RewardsController");
        }
    }

    function _setupUsers() internal {
        // Users are from test mnemonic indices 0-4
        string
            memory mnemonic = "test test test test test test test test test test test junk";

        for (uint256 i = 0; i < NUM_USERS; i++) {
            (address user, uint256 key) = deriveRememberKey(
                mnemonic,
                uint32(i)
            );
            users.push(user);
            userKeys.push(key);
            console.log("User", i, ":", user);
        }
    }

    // ============ UniswapV2 ============

    function _deployUniswapV2() internal {
        console.log("\n--- Deploying UniswapV2 ---");

        factory = deployFactory(deployer);
        router = deployRouter(factory, weth);

        console.log("Factory:", address(factory));
        console.log("Router:", address(router));
    }

    function _createKskdPairs() internal {
        console.log("\n--- Creating KSKD pairs ---");
        string[] memory symbols = getTokenSymbols();
        for (uint256 i = 0; i < symbols.length; i++) {
            _createKskdPairForSymbol(symbols[i]);
        }
    }

    function _createKskdPairForSymbol(string memory symbol) internal {
        address token = getTokenConfig(symbol).tokenAddress;
        if (token == address(0) || token == kskd) return;

        address pair = factory.createPair(kskd, token);
        console.log("Pair KSKD/", symbol, ":", pair);

        uint256 tokenPrice = _safeGetAssetPrice(token);
        if (tokenPrice == 0) {
            console.log("Skipping - no price");
            return;
        }

        _addKskdPairLiquidity(
            token,
            tokenPrice,
            getTokenConfig(symbol).decimals
        );
    }

    function _addKskdPairLiquidity(
        address token,
        uint256 tokenPrice,
        uint8 decimals
    ) internal {
        uint256 kskdPrice = _getKskdPrice();
        uint256 tokenAmount = (KSKD_LIQUIDITY * kskdPrice) / tokenPrice;
        tokenAmount = (tokenAmount * (10 ** decimals)) / 1e18;

        IMintable(kskd).mint(deployer, KSKD_LIQUIDITY);
        IMintable(token).mint(deployer, tokenAmount);

        IERC20(kskd).approve(address(router), KSKD_LIQUIDITY);
        IERC20(token).approve(address(router), tokenAmount);

        router.addLiquidity(
            kskd,
            token,
            KSKD_LIQUIDITY,
            tokenAmount,
            0,
            0,
            deployer,
            block.timestamp + 365 days // Large deadline to survive time warps
        );
        console.log("Liquidity added");
    }

    function _getKskdPrice() internal pure returns (uint256) {
        // KSKD is not in Aave oracle, use fixed price $0.10
        return 0.10e8; // $0.10 default
    }

    function _safeGetAssetPrice(address token) internal view returns (uint256) {
        // First try oracle (if available)
        if (oracle != address(0)) {
            uint256 price = IAaveOracle(oracle).getAssetPrice(token);
            if (price > 0) return price;
        }
        // Fallback to hardcoded prices for local dev
        return _getFallbackPrice(token);
    }

    function _getFallbackPrice(address token) internal view returns (uint256) {
        // Hardcoded prices for local development (8 decimals like Chainlink)
        // December 2025 prices - compare addresses directly
        if (token == getTokenConfig("USDC").tokenAddress) return 1e8; // $1.00
        if (token == getTokenConfig("WBTC").tokenAddress) return 97_000e8; // $97,000
        if (token == getTokenConfig("WETH").tokenAddress) return 3_400e8; // $3,400
        if (token == getTokenConfig("WIKAS").tokenAddress) return 0.11e8; // $0.11
        return 0;
    }

    // ============ Positions ============

    function _createPositions() internal {
        console.log("\n--- Creating user positions ---");

        // Phase 1: Supply for all users
        for (uint256 u = 0; u < users.length; u++) {
            _createUserPosition(u);
        }

        // Add liquidity from deployer for all assets
        _addDeployerLiquidity();

        // Phase 2: Borrow (after liquidity is available)
        console.log("\n--- Creating borrows ---");
        for (uint256 u = 0; u < users.length; u++) {
            uint256 seed = uint256(
                keccak256(abi.encodePacked(block.timestamp, u))
            );
            _borrowForUser(users[u], seed, userKeys[u]);
        }

        // Phase 3: Create high utilization with deployer borrows
        _createHighUtilization();
    }

    function _addDeployerLiquidity() internal {
        console.log("\n--- Adding deployer liquidity for all assets ---");
        string[] memory symbols = getTokenSymbols();

        for (uint256 i = 0; i < symbols.length; i++) {
            TokenConfig memory tokenConfig = getTokenConfig(symbols[i]);
            if (tokenConfig.tokenAddress == address(0)) continue;

            uint256 price = _safeGetAssetPrice(tokenConfig.tokenAddress);
            if (price == 0) continue;

            uint256 liquidityUsd = 5_000 * 1e8;
            uint256 amount = (liquidityUsd * (10 ** tokenConfig.decimals)) /
                price;

            IMintable(tokenConfig.tokenAddress).mint(deployer, amount);
            IERC20(tokenConfig.tokenAddress).approve(poolProxy, amount);
            IPool(poolProxy).supply(
                tokenConfig.tokenAddress,
                amount,
                deployer,
                0
            );
            console.log("  Added liquidity for", symbols[i]);
        }
    }

    function _createHighUtilization() internal {
        console.log("\n--- Creating high utilization (40-50%) ---");
        string[] memory symbols = getTokenSymbols();

        for (uint256 i = 0; i < symbols.length; i++) {
            TokenConfig memory tokenConfig = getTokenConfig(symbols[i]);
            if (tokenConfig.tokenAddress == address(0)) continue;

            address aToken = IPool(poolProxy)
                .getReserveData(tokenConfig.tokenAddress)
                .aTokenAddress;
            if (aToken == address(0)) continue;

            uint256 totalLiquidity = IERC20(tokenConfig.tokenAddress).balanceOf(
                aToken
            );
            if (totalLiquidity == 0) continue;

            (, , , , , uint256 healthFactor) = IPool(poolProxy)
                .getUserAccountData(deployer);
            if (healthFactor < 1.5e18) {
                console.log("  Skipping borrow - health factor too low");
                continue;
            }

            uint256 borrowAmount = (totalLiquidity * 30) / 100;
            if (borrowAmount == 0) continue;

            IPool(poolProxy).borrow(
                tokenConfig.tokenAddress,
                borrowAmount,
                2,
                0,
                deployer
            );
            console.log("  Borrowed 30% of", symbols[i]);
        }
    }

    function _createUserPosition(uint256 userIndex) internal {
        address user = users[userIndex];
        uint256 userKey = userKeys[userIndex];
        console.log("\nUser", userIndex, "positions:");

        uint256 seed = uint256(
            keccak256(abi.encodePacked(block.timestamp, userIndex))
        );

        // Supply tokens
        _supplyForUser(user, seed, userKey);

        // Stake KSKD
        _stakeForUser(user, seed, userKey);
    }

    function _supplyForUser(
        address user,
        uint256 seed,
        uint256 userKey
    ) internal {
        string[] memory symbols = getTokenSymbols();
        uint256 supplyUsd = _randomRange(
            seed,
            BASE_SUPPLY_USD,
            SUPPLY_VARIANCE_PCT
        );
        uint256 tokenSeed = seed >> 128;

        for (uint256 t = 0; t < symbols.length; t++) {
            address token = getTokenConfig(symbols[t]).tokenAddress;
            if (token == address(0)) continue;

            uint256 price = _safeGetAssetPrice(token);
            if (price == 0) continue;

            uint8 dec = getTokenConfig(symbols[t]).decimals;
            uint256 amount = (supplyUsd * (10 ** dec)) / price / symbols.length;
            if (amount == 0) continue;

            _doSupply(user, userKey, token, amount);
        }
    }

    function _doSupply(
        address user,
        uint256 userKey,
        address token,
        uint256 amount
    ) internal {
        console.log("  Supply:", amount, "of", token);
        IMintable(token).mint(user, amount);
        vm.stopBroadcast();
        vm.startBroadcast(userKey);
        IERC20(token).approve(poolProxy, amount);
        IPool(poolProxy).supply(token, amount, user, 0);
        console.log("    OK");
        vm.stopBroadcast();
        vm.startBroadcast(deployerKey);
    }

    function _borrowForUser(
        address user,
        uint256 seed,
        uint256 userKey
    ) internal {
        if (poolProxy == address(0)) {
            console.log("  Skipped - no pool");
            return;
        }

        uint256 borrowSeed = uint256(
            keccak256(abi.encodePacked(seed, "borrow"))
        );
        uint256 borrowRatio = _randomRange(
            borrowSeed,
            BORROW_RATIO_BASE * 100,
            BORROW_RATIO_VARIANCE
        );

        (uint256 totalCollateral, , , , , ) = IPool(poolProxy)
            .getUserAccountData(user);
        console.log("  Collateral USD:", totalCollateral / 1e8);
        if ((totalCollateral * borrowRatio) / 10000 < 1e8) {
            console.log("  User skipped (low collateral)");
            return;
        }

        address usdc = getTokenConfig("USDC").tokenAddress;
        uint256 price = _safeGetAssetPrice(usdc);
        if (usdc == address(0) || price == 0) {
            console.log("  User skipped (no USDC price)");
            return;
        }

        uint256 borrowAmt = (((totalCollateral * borrowRatio) / 10000) * 1e6) /
            price;

        console.log("  Borrow USDC:", borrowAmt / 1e6, "USD");
        _doBorrow(user, userKey, usdc, borrowAmt);
    }

    function _doBorrow(
        address user,
        uint256 userKey,
        address token,
        uint256 amount
    ) internal {
        if (amount < 1e6) {
            console.log("  Borrow skipped (too small):", amount);
            return;
        }

        (, , , , , uint256 healthFactor) = IPool(poolProxy).getUserAccountData(
            user
        );
        if (healthFactor < 1.5e18) {
            console.log("  Borrow skipped (health factor too low)");
            return;
        }

        console.log("  Borrow:", amount, "of", token);
        vm.stopBroadcast();
        vm.startBroadcast(userKey);
        IPool(poolProxy).borrow(token, amount, 2, 0, user);
        console.log("    OK");
        vm.stopBroadcast();
        vm.startBroadcast(deployerKey);
    }

    function _stakeForUser(
        address user,
        uint256 seed,
        uint256 userKey
    ) internal {
        if (kskd == address(0) || stKskdVault == address(0)) {
            console.log("  Skipped - no KSKD or stKSKD vault");
            return;
        }

        uint256 stakeAmount = _randomRange(seed >> 64, 1000 ether, 80);
        console.log("  Stake KSKD:", stakeAmount / 1e18, "tokens");
        IMintable(kskd).mint(user, stakeAmount);

        vm.stopBroadcast();
        vm.startBroadcast(userKey);
        IERC20(kskd).approve(stKskdVault, stakeAmount);
        StKSKDVault(stKskdVault).stake(stakeAmount);
        vm.stopBroadcast();
        vm.startBroadcast(deployerKey);
    }

    // ============ Epoch Simulation ============

    function _simulateEpochs() internal {
        console.log("\n--- Simulating epochs ---");
        for (uint256 e = 0; e < NUM_EPOCHS_TO_SIMULATE; e++) {
            _simulateSingleEpoch(e);
        }
    }

    function _simulateSingleEpoch(uint256 epochIndex) internal {
        console.log("\nEpoch", epochIndex);
        _advanceTime(EPOCH_DURATION);

        // Simulate realistic market activity
        _simulateMarketActivity(epochIndex);

        // Sync all users participation
        for (uint256 u = 0; u < users.length; u++) {
            KaskadStrategy(strategy).syncParticipation(users[u]);
        }

        if (epochIndex > 0) {
            _tryVoteAndFinalize();
        }
    }

    /// @notice Simulate realistic market behavior during epoch
    function _simulateMarketActivity(uint256 epochIndex) internal {
        uint256 seed = uint256(
            keccak256(abi.encodePacked("market", epochIndex))
        );

        for (uint256 u = 0; u < users.length; u++) {
            uint256 userSeed = uint256(keccak256(abi.encodePacked(seed, u)));

            // 30% chance of repayment activity
            if (userSeed % 100 < 30) {
                _simulateRepayment(users[u], userKeys[u], userSeed);
            }

            // 20% chance of additional supply
            if ((userSeed >> 8) % 100 < 20) {
                _simulateAdditionalSupply(
                    users[u],
                    userKeys[u],
                    userSeed >> 16
                );
            }

            // 15% chance of additional borrow
            if ((userSeed >> 24) % 100 < 15) {
                _simulateAdditionalBorrow(
                    users[u],
                    userKeys[u],
                    userSeed >> 32
                );
            }
        }
    }

    function _simulateRepayment(
        address user,
        uint256 userKey,
        uint256 seed
    ) internal {
        address usdc = getTokenConfig("USDC").tokenAddress;

        // Get current debt
        (, , uint256 debtBase, , , ) = IPool(poolProxy).getUserAccountData(
            user
        );
        if (debtBase < 10e8) return; // Less than $10 debt

        // Repay 10-50% of debt
        uint256 repayPercent = 10 + (seed % 41);
        uint256 repayUsd = (debtBase * repayPercent) / 100;
        uint256 repayAmount = (repayUsd * 1e6) / 1e8; // Convert to USDC (6 decimals)

        if (repayAmount < 1e6) return; // Less than $1

        // Mint USDC to user for repayment (simulating income)
        IMintable(usdc).mint(user, repayAmount);

        vm.stopBroadcast();
        vm.startBroadcast(userKey);
        IERC20(usdc).approve(poolProxy, repayAmount);
        IPool(poolProxy).repay(usdc, repayAmount, 2, user);
        console.log("  User repaid", repayAmount / 1e6, "USDC");
        vm.stopBroadcast();
        vm.startBroadcast(deployerKey);
    }

    function _simulateAdditionalSupply(
        address user,
        uint256 userKey,
        uint256 seed
    ) internal {
        string[] memory symbols = getTokenSymbols();
        uint256 tokenIndex = seed % symbols.length;
        TokenConfig memory tokenConfig = getTokenConfig(symbols[tokenIndex]);

        if (tokenConfig.tokenAddress == address(0)) return;

        uint256 price = _safeGetAssetPrice(tokenConfig.tokenAddress);
        if (price == 0) return;

        // Supply $10-100 worth
        uint256 supplyUsd = (10 + (seed % 91)) * 1e8;
        uint256 amount = (supplyUsd * (10 ** tokenConfig.decimals)) / price;

        if (amount == 0) return;

        IMintable(tokenConfig.tokenAddress).mint(user, amount);

        vm.stopBroadcast();
        vm.startBroadcast(userKey);
        IERC20(tokenConfig.tokenAddress).approve(poolProxy, amount);
        IPool(poolProxy).supply(tokenConfig.tokenAddress, amount, user, 0);
        console.log("  User supplied", symbols[tokenIndex]);
        vm.stopBroadcast();
        vm.startBroadcast(deployerKey);
    }

    function _simulateAdditionalBorrow(
        address user,
        uint256 userKey,
        uint256 seed
    ) internal {
        address usdc = getTokenConfig("USDC").tokenAddress;

        // Check available borrow
        (, , uint256 availableBorrow, , , ) = IPool(poolProxy)
            .getUserAccountData(user);
        if (availableBorrow < 10e8) return; // Less than $10 available

        // Borrow 5-20% of available
        uint256 borrowPercent = 5 + (seed % 16);
        uint256 borrowUsd = (availableBorrow * borrowPercent) / 100;
        uint256 borrowAmount = (borrowUsd * 1e6) / 1e8;

        if (borrowAmount < 1e6) return;

        (, , , , , uint256 healthFactor) = IPool(poolProxy).getUserAccountData(
            user
        );
        if (healthFactor < 1.5e18) return;

        vm.stopBroadcast();
        vm.startBroadcast(userKey);
        IPool(poolProxy).borrow(usdc, borrowAmount, 2, 0, user);
        console.log("  User borrowed", borrowAmount / 1e6, "USDC");
        vm.stopBroadcast();
        vm.startBroadcast(deployerKey);
    }

    function _tryVoteAndFinalize() internal {
        uint256 currentEpoch = KaskadGovernor(governor).currentEpoch();
        if (currentEpoch <= 1) return;

        uint256 voteEpoch = currentEpoch - 1;

        if (KaskadGovernor(governor).epochFinalized(voteEpoch)) return;

        uint256 epochEnd = KaskadGovernor(governor).end(voteEpoch);
        uint256 votingWindowEnd = epochEnd + 7 days;

        // Move to voting window if needed
        if (block.timestamp < epochEnd) {
            _advanceTimeTo(epochEnd + 1);
        }

        // Only vote if still in voting window
        if (block.timestamp <= votingWindowEnd) {
            _usersVote(voteEpoch);
        }

        // Move past voting window for finalization
        if (block.timestamp <= votingWindowEnd) {
            _advanceTimeTo(votingWindowEnd + 1);
        }

        KaskadGovernor(governor).finalizeEpoch(voteEpoch);
        console.log("  Epoch", voteEpoch, "finalized");
    }

    function _usersVote(uint256 voteEpoch) internal {
        DecisionParams.Decision decision = DecisionParams
            .Decision
            .TVL_MIN_SUPPLY_USD;
        IKaskadStrategy strat = KaskadGovernor(governor).strategy();

        for (uint256 u = 0; u < users.length; u++) {
            bool alreadyVoted = KaskadGovernor(governor).hasVoted(
                voteEpoch,
                users[u],
                decision
            );
            if (alreadyVoted) continue;

            uint256 weight = strat.votingWeight(users[u]);
            if (weight == 0) continue;

            // TVL_MIN_SUPPLY_USD range: 85-115
            uint16 voteValue = uint16(90 + (u % 6) * 4); // 90, 94, 98, 102, 106, 110

            vm.stopBroadcast();
            vm.startPrank(users[u]);
            KaskadGovernor(governor).vote(decision, voteValue);
            console.log("  User", u, "voted");
            vm.stopPrank();
            vm.startBroadcast(deployerKey);
        }
    }

    // ============ Report ============

    function _saveReport() internal {
        string memory json = "";

        json = vm.serializeAddress("local", "uniswapFactory", address(factory));
        json = vm.serializeAddress("local", "uniswapRouter", address(router));
        json = vm.serializeUint(
            "local",
            "epochsSimulated",
            NUM_EPOCHS_TO_SIMULATE
        );
        json = vm.serializeUint("local", "usersWithPositions", users.length);
        json = vm.serializeUint("local", "timestamp", block.timestamp);

        // Serialize users
        string memory usersJson = "";
        for (uint256 i = 0; i < users.length; i++) {
            usersJson = vm.serializeAddress("users", vm.toString(i), users[i]);
        }
        json = vm.serializeString("local", "users", usersJson);

        // Serialize snapshots as uint
        string memory snapshotsJson = "";
        snapshotsJson = vm.serializeUint("snapshots", "ready", snapshotReady);
        snapshotsJson = vm.serializeUint(
            "snapshots",
            "positions",
            snapshotPositions
        );
        snapshotsJson = vm.serializeUint("snapshots", "epochs", snapshotEpochs);
        json = vm.serializeString("local", "snapshots", snapshotsJson);

        vm.writeFile("reports/local-full-deploy.json", json);
        console.log("\nReport saved to reports/local-full-deploy.json");
    }

    // ============ Helpers ============

    function _randomRange(
        uint256 seed,
        uint256 base,
        uint256 variancePct
    ) internal pure returns (uint256) {
        // Cap variance to avoid underflow
        if (variancePct >= 100) variancePct = 99;
        uint256 variance = (base * variancePct) / 100;
        if (variance == 0) return base;

        uint256 random = seed % (variance * 2 + 1);
        // Safe math: ensure we don't underflow
        if (random < variance) {
            return base - (variance - random);
        } else {
            return base + (random - variance);
        }
    }

    /// @notice Advance time by delta seconds using Anvil RPC
    /// @dev Must stop broadcast before calling, as vm.warp cannot be used inside broadcast
    function _advanceTime(uint256 delta) internal {
        uint256 newTime = block.timestamp + delta;
        // Stop broadcast to use cheatcodes
        vm.stopBroadcast();
        // Update forge internal state
        vm.warp(newTime);
        // Set next block timestamp on Anvil and mine a block
        string memory params = string(
            abi.encodePacked("[", vm.toString(newTime), "]")
        );
        vm.rpc("evm_setNextBlockTimestamp", params);
        vm.rpc("evm_mine", "[]");
        // Resume broadcast
        vm.startBroadcast(deployerKey);
    }

    /// @notice Advance time to specific timestamp using Anvil RPC
    function _advanceTimeTo(uint256 targetTimestamp) internal {
        if (block.timestamp < targetTimestamp) {
            // Stop broadcast to use cheatcodes
            vm.stopBroadcast();
            vm.warp(targetTimestamp);
            // Set next block timestamp on Anvil and mine a block
            string memory params = string(
                abi.encodePacked("[", vm.toString(targetTimestamp), "]")
            );
            vm.rpc("evm_setNextBlockTimestamp", params);
            vm.rpc("evm_mine", "[]");
            // Resume broadcast
            vm.startBroadcast(deployerKey);
        }
    }
}
