// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {
    ConfiguratorInputTypes
} from "@aave-v3-origin/src/contracts/protocol/libraries/types/ConfiguratorInputTypes.sol";
import {
    IAaveOracle
} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {
    IPoolAddressesProvider
} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {
    IPoolConfigurator
} from "@aave-v3-origin/src/contracts/interfaces/IPoolConfigurator.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {
    IDefaultInterestRateStrategyV2
} from "@aave-v3-origin/src/contracts/interfaces/IDefaultInterestRateStrategyV2.sol";
import {
    DataTypes
} from "@aave-v3-origin/src/contracts/protocol/libraries/types/DataTypes.sol";
import {
    MarketReport
} from "@aave-v3-origin/src/deployments/interfaces/IMarketReportTypes.sol";
import {
    KaskadMarketConfig,
    MarketInfra
} from "../../src/config/kaskad/KaskadMarketConfig.sol";
import {Environment} from "../../script/utils/Environment.sol";
import {
    DeployKaskadTokenomics
} from "../../script/DeployKaskadTokenomics.s.sol";
import {DeployMockPriceOracle} from "../../script/DeployMockPriceOracle.s.sol";
import {
    KaskadMetadataReporter
} from "../../script/utils/KaskadMetadataReporter.sol";
import {
    KaskadTokenomicsReporter
} from "../../script/utils/KaskadTokenomicsReporter.sol";
import {Aggregator} from "../../src/mocks/Aggregator.sol";
import {MockPriceOracle} from "../../src/mocks/MockPriceOracle.sol";

contract MarketConfigHarness is KaskadMarketConfig {
    function setMarketInfraStruct(MarketInfra memory m) external {
        marketInfra = m;
    }

    function setPoolAddress(address p) external {
        pool = IPool(p);
    }

    function callInitializeReserves(
        IPoolConfigurator configurator,
        uint256 adminKey
    ) external {
        initializeReserves(configurator, adminKey);
    }

    function callConfigureRiskParameters(
        IPoolConfigurator configurator,
        uint256 adminKey
    ) external {
        configureRiskParameters(configurator, adminKey);
    }

    function callSetPriceSources(
        IAaveOracle oracle,
        uint256 adminKey
    ) external {
        setPriceSources(oracle, adminKey);
    }

    function callSetSupplyAndBorrowCaps(
        IPoolConfigurator configurator,
        uint256 adminKey
    ) external {
        setSupplyAndBorrowCaps(configurator, adminKey);
    }

    function callConfigureAdditionalSettings(
        IPoolConfigurator configurator,
        uint256 adminKey
    ) external {
        configureAdditionalSettings(configurator, adminKey);
    }

    function simulateInitializeReserves(
        IPoolConfigurator configurator
    ) external {
        string[] memory symbols = getTokenSymbols();
        ConfiguratorInputTypes.InitReserveInput[]
            memory inputReserves = new ConfiguratorInputTypes.InitReserveInput[](
                symbols.length
            );

        uint256 inputReservesLength;

        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;
            if (
                pool.getReserveData(tokenConfig.tokenAddress).aTokenAddress !=
                address(0)
            ) {
                continue;
            }

            inputReserves[inputReservesLength] = ConfiguratorInputTypes
                .InitReserveInput({
                    aTokenImpl: marketInfra.aToken,
                    variableDebtTokenImpl: marketInfra.vToken,
                    useVirtualBalance: tokenConfig.useVirtualBalance,
                    interestRateStrategyAddress: marketInfra
                        .interestRateStrategy,
                    underlyingAsset: tokenConfig.tokenAddress,
                    treasury: marketInfra.treasury,
                    incentivesController: marketInfra.rewardsControllerProxy,
                    aTokenName: string.concat("Kaskad ", symbol),
                    aTokenSymbol: string.concat("ka", symbol),
                    variableDebtTokenName: string.concat(
                        "Kaskad Variable Debt ",
                        symbol
                    ),
                    variableDebtTokenSymbol: string.concat("v", symbol),
                    params: bytes(""),
                    interestRateData: abi.encode(
                        IDefaultInterestRateStrategyV2.InterestRateData({
                            optimalUsageRatio: uint16(
                                tokenConfig.interestRateData.optimalUsageRatio
                            ),
                            baseVariableBorrowRate: uint32(
                                tokenConfig
                                    .interestRateData
                                    .baseVariableBorrowRate
                            ),
                            variableRateSlope1: uint32(
                                tokenConfig.interestRateData.variableRateSlope1
                            ),
                            variableRateSlope2: uint32(
                                tokenConfig.interestRateData.variableRateSlope2
                            )
                        })
                    )
                });

            inputReservesLength++;
        }

        ConfiguratorInputTypes.InitReserveInput[]
            memory finalInputReserves = new ConfiguratorInputTypes.InitReserveInput[](
                inputReservesLength
            );

        for (uint256 i = 0; i < inputReservesLength; i++) {
            finalInputReserves[i] = inputReserves[i];
        }

        configurator.initReserves(finalInputReserves);
    }

    function simulateConfigureRiskParameters(
        IPoolConfigurator configurator
    ) external {
        string[] memory symbols = getTokenSymbols();
        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;
            if (
                pool.getReserveData(tokenConfig.tokenAddress).aTokenAddress ==
                address(0)
            ) {
                continue;
            }

            configurator.configureReserveAsCollateral(
                tokenConfig.tokenAddress,
                tokenConfig.riskParams.ltv,
                tokenConfig.riskParams.liquidationThreshold,
                tokenConfig.riskParams.liquidationBonus
            );
        }
    }

    function simulateSetSupplyAndBorrowCaps(
        IPoolConfigurator configurator
    ) external {
        string[] memory symbols = getTokenSymbols();
        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;
            if (
                pool.getReserveData(tokenConfig.tokenAddress).aTokenAddress ==
                address(0)
            ) {
                continue;
            }

            configurator.setSupplyCap(
                tokenConfig.tokenAddress,
                tokenConfig.caps.supplyCap
            );
            configurator.setBorrowCap(
                tokenConfig.tokenAddress,
                tokenConfig.caps.borrowCap
            );
        }
    }

    function simulateConfigureAdditionalSettings(
        IPoolConfigurator configurator
    ) external {
        string[] memory symbols = getTokenSymbols();
        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;
            if (
                pool.getReserveData(tokenConfig.tokenAddress).aTokenAddress ==
                address(0)
            ) {
                continue;
            }

            configurator.setReserveFactor(
                tokenConfig.tokenAddress,
                tokenConfig.reserveFactor
            );

            if (tokenConfig.borrowingEnabled) {
                configurator.setReserveBorrowing(
                    tokenConfig.tokenAddress,
                    true
                );
            }

            configurator.setReserveActive(tokenConfig.tokenAddress, true);
        }
    }
}

contract DummyPool {
    mapping(address => DataTypes.ReserveDataLegacy) internal reserves;

    function setReserve(address asset, address aToken) external {
        DataTypes.ReserveDataLegacy memory data;
        data.aTokenAddress = aToken;
        reserves[asset] = data;
    }

    function getReserveData(
        address asset
    ) external view returns (DataTypes.ReserveDataLegacy memory) {
        return reserves[asset];
    }
}

contract DummyConfigurator {
    ConfiguratorInputTypes.InitReserveInput[] public lastInit;

    struct CollateralCall {
        address asset;
        uint256 ltv;
        uint256 liquidationThreshold;
        uint256 liquidationBonus;
    }

    struct CapCall {
        address asset;
        uint256 value;
    }

    struct ReserveSetting {
        address asset;
        uint256 factor;
        bool borrowing;
        bool active;
    }

    CollateralCall[] public collateralCalls;
    CapCall[] public supplyCaps;
    CapCall[] public borrowCaps;
    ReserveSetting[] public reserveSettings;

    function initReserves(
        ConfiguratorInputTypes.InitReserveInput[] calldata input
    ) external {
        delete lastInit;
        for (uint256 i = 0; i < input.length; i++) {
            lastInit.push(input[i]);
        }
    }

    function configureReserveAsCollateral(
        address asset,
        uint256 ltv,
        uint256 liquidationThreshold,
        uint256 liquidationBonus
    ) external {
        collateralCalls.push(
            CollateralCall(asset, ltv, liquidationThreshold, liquidationBonus)
        );
    }

    function setSupplyCap(address asset, uint256 cap) external {
        supplyCaps.push(CapCall(asset, cap));
    }

    function setBorrowCap(address asset, uint256 cap) external {
        borrowCaps.push(CapCall(asset, cap));
    }

    function setReserveFactor(address asset, uint256 factor) external {
        reserveSettings.push(ReserveSetting(asset, factor, false, false));
    }

    function setReserveBorrowing(address asset, bool borrowing) external {
        reserveSettings.push(ReserveSetting(asset, 0, borrowing, false));
    }

    function setReserveActive(address asset, bool active) external {
        reserveSettings.push(ReserveSetting(asset, 0, false, active));
    }

    function lastInitLength() external view returns (uint256) {
        return lastInit.length;
    }

    function getLastInit(
        uint256 index
    ) external view returns (ConfiguratorInputTypes.InitReserveInput memory) {
        return lastInit[index];
    }

    function collateralLength() external view returns (uint256) {
        return collateralCalls.length;
    }

    function collateralAt(
        uint256 index
    ) external view returns (CollateralCall memory) {
        return collateralCalls[index];
    }

    function supplyCapsLength() external view returns (uint256) {
        return supplyCaps.length;
    }

    function supplyCapAt(uint256 index) external view returns (CapCall memory) {
        return supplyCaps[index];
    }

    function borrowCapsLength() external view returns (uint256) {
        return borrowCaps.length;
    }

    function borrowCapAt(uint256 index) external view returns (CapCall memory) {
        return borrowCaps[index];
    }

    function reserveSettingsLength() external view returns (uint256) {
        return reserveSettings.length;
    }

    function reserveSettingAt(
        uint256 index
    ) external view returns (ReserveSetting memory) {
        return reserveSettings[index];
    }
}

contract DummyOracle is IAaveOracle {
    address[] public lastAssets;
    address[] public lastSources;

    function ADDRESSES_PROVIDER()
        external
        pure
        returns (IPoolAddressesProvider)
    {
        return IPoolAddressesProvider(address(0));
    }

    function setAssetSources(
        address[] calldata assets,
        address[] calldata sources
    ) external {
        lastAssets = assets;
        lastSources = sources;
    }

    function setFallbackOracle(address) external {}

    function getAssetsPrices(
        address[] calldata assets
    ) external pure returns (uint256[] memory) {
        uint256[] memory prices = new uint256[](assets.length);
        return prices;
    }

    function getSourceOfAsset(address asset) external view returns (address) {
        for (uint256 i = 0; i < lastAssets.length; i++) {
            if (lastAssets[i] == asset) return lastSources[i];
        }
        return address(0);
    }

    function getFallbackOracle() external pure returns (address) {
        return address(0);
    }

    function BASE_CURRENCY() external pure returns (address) {
        return address(0);
    }

    function BASE_CURRENCY_UNIT() external pure returns (uint256) {
        return 1e8;
    }

    function getAssetPrice(address) external pure returns (uint256) {
        return 0;
    }

    function assetsLength() external view returns (uint256) {
        return lastAssets.length;
    }

    function sourcesLength() external view returns (uint256) {
        return lastSources.length;
    }

    function assetAt(uint256 index) external view returns (address) {
        return lastAssets[index];
    }

    function sourceAt(uint256 index) external view returns (address) {
        return lastSources[index];
    }
}

contract DummyAddressesProvider {
    address public priceOracle;
    address public dataProvider;
    address public pool;

    constructor(address priceOracle_, address dataProvider_, address pool_) {
        priceOracle = priceOracle_;
        dataProvider = dataProvider_;
        pool = pool_;
    }

    function getPriceOracle() external view returns (address) {
        return priceOracle;
    }

    function getPoolDataProvider() external view returns (address) {
        return dataProvider;
    }

    function getPool() external view returns (address) {
        return pool;
    }
}

contract DummyDataProvider {
    function getReserveTokensAddresses(
        address
    ) external pure returns (address, address, address) {
        return (address(0), address(0), address(0));
    }
}

contract DummyStrategyPool {
    function getReservesList() external pure returns (address[] memory) {
        return new address[](0);
    }

    function getUserAccountData(
        address
    )
        external
        pure
        returns (uint256, uint256, uint256, uint256, uint256, uint256)
    {
        return (0, 0, 0, 0, 0, 0);
    }
}

contract CoverageExtTest is Test {
    MarketConfigHarness internal config;
    DummyPool internal pool;
    DummyConfigurator internal configurator;
    DummyOracle internal oracle;

    string internal constant CONFIG_NAME = "testcov";
    string internal configPath;

    function setUp() public {
        configPath = string.concat("chains/", CONFIG_NAME, ".json");
        string memory json = string(
            abi.encodePacked(
                '{"baseTokenAggregator":"AAA","referenceCurrencyAggregator":"BBB","priceOracle":"0x0000000000000000000000000000000000000010","tokens":{',
                '"AAA":{"address":"0x0000000000000000000000000000000000000001","borrowingEnabled":true,"caps":{"borrowCap":1,"supplyCap":2},"decimals":18,"id":"aaa","interestRateData":{"baseVariableBorrowRate":1,"optimalUsageRatio":2,"variableRateSlope1":3,"variableRateSlope2":4},"priceFeed":"0x0000000000000000000000000000000000000003","reserveFactor":5,"riskParams":{"liquidationBonus":6,"liquidationThreshold":7,"ltv":8},"useVirtualBalance":false},',
                '"BBB":{"address":"0x0000000000000000000000000000000000000002","borrowingEnabled":true,"caps":{"borrowCap":3,"supplyCap":4},"decimals":6,"id":"bbb","interestRateData":{"baseVariableBorrowRate":5,"optimalUsageRatio":6,"variableRateSlope1":7,"variableRateSlope2":8},"priceFeed":"0x0000000000000000000000000000000000000004","reserveFactor":9,"riskParams":{"liquidationBonus":10,"liquidationThreshold":11,"ltv":12},"useVirtualBalance":true}}}'
            )
        );
        vm.writeFile(configPath, json);
        vm.setEnv("CONFIG_NAME", CONFIG_NAME);

        pool = new DummyPool();
        configurator = new DummyConfigurator();
        oracle = new DummyOracle();
        config = new MarketConfigHarness();
    }

    function testEnvironmentLoadAndGetters() public {
        string[] memory symbols = config.getTokenSymbols();
        assertEq(symbols.length, 2);
        assertEq(
            config.getBaseTokenAddress(),
            0x0000000000000000000000000000000000000001
        );
        assertEq(
            config.getReferenceCurrencyAddress(),
            0x0000000000000000000000000000000000000002
        );
        assertEq(
            config.getPriceOracle(),
            0x0000000000000000000000000000000000000010
        );
        Environment.TokenConfig memory token = config.getTokenConfig("AAA");
        assertEq(token.caps.supplyCap, 2);
        assertEq(token.riskParams.ltv, 8);
        assertEq(token.borrowingEnabled, true);
    }

    function testSetPriceOracleAndTokens() public {
        address newOracle = address(0x2222);
        config.setPriceOracle(newOracle);
        assertEq(config.getPriceOracle(), newOracle);

        string[] memory symbols = new string[](2);
        symbols[0] = "AAA";
        symbols[1] = "BBB";
        address[] memory addresses_ = new address[](2);
        addresses_[0] = address(0x1234);
        addresses_[1] = address(0x5678);
        config.setTokens(symbols, addresses_);
        Environment.TokenConfig memory tokenA = config.getTokenConfig("AAA");
        Environment.TokenConfig memory tokenB = config.getTokenConfig("BBB");
        assertEq(tokenA.tokenAddress, address(0x1234));
        assertEq(tokenB.tokenAddress, address(0x5678));

        address[] memory priceFeeds = new address[](2);
        priceFeeds[0] = address(0x1111);
        priceFeeds[1] = address(0x2222);
        config.setPriceFeeds(symbols, priceFeeds);
        tokenA = config.getTokenConfig("AAA");
        tokenB = config.getTokenConfig("BBB");
        assertEq(tokenA.priceFeed, address(0x1111));
        assertEq(tokenB.priceFeed, address(0x2222));
    }

    function testSetTokensRevertsOnLengthMismatch() public {
        string[] memory symbols = new string[](1);
        symbols[0] = "AAA";
        address[] memory addresses_ = new address[](0);
        vm.expectRevert("Arrays length mismatch");
        config.setTokens(symbols, addresses_);
    }

    function testInitializeReservesAddsMissingOnly() public {
        pool.setReserve(0x0000000000000000000000000000000000000001, address(1));
        pool.setReserve(0x0000000000000000000000000000000000000002, address(0));
        config.setPoolAddress(address(pool));
        MarketInfra memory m;
        m.aToken = address(11);
        m.vToken = address(12);
        m.treasury = address(13);
        m.interestRateStrategy = address(14);
        m.rewardsControllerProxy = address(15);
        config.setMarketInfraStruct(m);
        config.simulateInitializeReserves(
            IPoolConfigurator(address(configurator))
        );
        assertEq(configurator.lastInitLength(), 1);
        ConfiguratorInputTypes.InitReserveInput memory input = configurator
            .getLastInit(0);
        assertEq(
            input.underlyingAsset,
            0x0000000000000000000000000000000000000002
        );
        assertEq(input.aTokenImpl, address(11));
        assertEq(input.variableDebtTokenImpl, address(12));
        assertEq(input.treasury, address(13));
        assertEq(input.incentivesController, address(15));
    }

    function testConfigureRiskParametersSkipsMissing() public {
        pool.setReserve(0x0000000000000000000000000000000000000001, address(1));
        pool.setReserve(0x0000000000000000000000000000000000000002, address(0));
        config.setPoolAddress(address(pool));
        config.simulateConfigureRiskParameters(
            IPoolConfigurator(address(configurator))
        );
        assertEq(configurator.collateralLength(), 1);
        DummyConfigurator.CollateralCall memory call0 = configurator
            .collateralAt(0);
        assertEq(call0.asset, 0x0000000000000000000000000000000000000001);
        assertEq(call0.ltv, 8);
        assertEq(call0.liquidationThreshold, 7);
        assertEq(call0.liquidationBonus, 6);
    }

    function testSetSupplyAndBorrowCaps() public {
        pool.setReserve(0x0000000000000000000000000000000000000001, address(1));
        pool.setReserve(0x0000000000000000000000000000000000000002, address(0));
        config.setPoolAddress(address(pool));
        config.simulateSetSupplyAndBorrowCaps(
            IPoolConfigurator(address(configurator))
        );
        assertEq(configurator.supplyCapsLength(), 1);
        assertEq(configurator.borrowCapsLength(), 1);
        DummyConfigurator.CapCall memory supplyCall = configurator.supplyCapAt(
            0
        );
        DummyConfigurator.CapCall memory borrowCall = configurator.borrowCapAt(
            0
        );
        assertEq(supplyCall.asset, 0x0000000000000000000000000000000000000001);
        assertEq(supplyCall.value, 2);
        assertEq(borrowCall.value, 1);
    }

    function testConfigureAdditionalSettings() public {
        pool.setReserve(0x0000000000000000000000000000000000000001, address(1));
        pool.setReserve(0x0000000000000000000000000000000000000002, address(0));
        config.setPoolAddress(address(pool));
        config.simulateConfigureAdditionalSettings(
            IPoolConfigurator(address(configurator))
        );
        assertEq(configurator.reserveSettingsLength(), 3);
        DummyConfigurator.ReserveSetting memory factor = configurator
            .reserveSettingAt(0);
        DummyConfigurator.ReserveSetting memory borrowing = configurator
            .reserveSettingAt(1);
        DummyConfigurator.ReserveSetting memory active = configurator
            .reserveSettingAt(2);
        assertEq(factor.asset, 0x0000000000000000000000000000000000000001);
        assertEq(factor.factor, 5);
        assertEq(borrowing.borrowing, true);
        assertEq(active.active, true);
    }

    function testSetPriceSourcesUsesValidTokens() public {
        config.callSetPriceSources(oracle, 5);
        assertEq(oracle.assetsLength(), 2);
        assertEq(oracle.sourcesLength(), 2);
        assertEq(oracle.assetAt(0), 0x0000000000000000000000000000000000000001);
        assertEq(
            oracle.sourceAt(0),
            0x0000000000000000000000000000000000000003
        );
    }

    function testInitializeReservesWithBroadcast() public {
        pool.setReserve(0x0000000000000000000000000000000000000001, address(1));
        pool.setReserve(0x0000000000000000000000000000000000000002, address(0));
        config.setPoolAddress(address(pool));
        MarketInfra memory m;
        m.aToken = address(11);
        m.vToken = address(12);
        m.treasury = address(13);
        m.interestRateStrategy = address(14);
        m.rewardsControllerProxy = address(15);
        config.setMarketInfraStruct(m);
        config.callInitializeReserves(
            IPoolConfigurator(address(configurator)),
            1
        );
        assertEq(configurator.lastInitLength(), 1);
    }

    function testConfigureRiskParametersWithBroadcast() public {
        pool.setReserve(0x0000000000000000000000000000000000000001, address(1));
        config.setPoolAddress(address(pool));
        config.callConfigureRiskParameters(
            IPoolConfigurator(address(configurator)),
            2
        );
        assertEq(configurator.collateralLength(), 1);
    }

    function testSetSupplyAndBorrowCapsWithBroadcast() public {
        pool.setReserve(0x0000000000000000000000000000000000000001, address(1));
        config.setPoolAddress(address(pool));
        config.callSetSupplyAndBorrowCaps(
            IPoolConfigurator(address(configurator)),
            3
        );
        assertEq(configurator.supplyCapsLength(), 1);
        assertEq(configurator.borrowCapsLength(), 1);
    }

    function testConfigureAdditionalSettingsWithBroadcast() public {
        pool.setReserve(0x0000000000000000000000000000000000000001, address(1));
        config.setPoolAddress(address(pool));
        config.callConfigureAdditionalSettings(
            IPoolConfigurator(address(configurator)),
            4
        );
        assertEq(configurator.reserveSettingsLength(), 3);
    }
}

contract DeployTokenomicsTest is Test {
    DeployKaskadTokenomics internal script;
    DummyOracle internal oracle;
    DummyAddressesProvider internal provider;
    DummyStrategyPool internal strategyPool;

    function setUp() public {
        oracle = new DummyOracle();
        strategyPool = new DummyStrategyPool();
        provider = new DummyAddressesProvider(
            address(oracle),
            address(new DummyDataProvider()),
            address(strategyPool)
        );
        vm.setEnv("DEPLOYER_KEY", "1");

        // Create mock JSON report for DeployKaskadTokenomics
        string memory reportJson = string(
            abi.encodePacked(
                '{"poolAddressesProvider":"',
                vm.toString(address(provider)),
                '","aaveOracle":"',
                vm.toString(address(oracle)),
                '"}'
            )
        );
        vm.writeFile("reports/local-market-deployment.json", reportJson);
    }

    function testRunDeploysAndLinks() public {
        script = new DeployKaskadTokenomics();
        DeployKaskadTokenomics.Contracts memory c = script.run();
        assertEq(address(c.strategy.governor()), address(c.governor));
        assertEq(
            address(c.rewardsController.activityTracker()),
            address(c.activityTracker)
        );
        assertTrue(
            c.communityVesting.hasRole(
                c.communityVesting.GROWTH_POOL_ROLE(),
                address(c.growthPool)
            )
        );
    }
}

contract MockPriceOracleTest is Test {
    function testSetPriceCreatesAggregator() public {
        MockPriceOracle oracle = new MockPriceOracle();
        address token = address(0x1234);
        oracle.setPrice(token, 10);
        Aggregator agg = oracle.aggregators(token);
        assertEq(address(agg.owner()), address(oracle));
        assertEq(agg.latestAnswer(), 10);
        oracle.setPrice(token, 20);
        assertEq(agg.latestAnswer(), 20);
    }
}

contract AggregatorTest is Test {
    function testAggregatorRoundData() public {
        Aggregator agg = new Aggregator(50);
        (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        ) = agg.latestRoundData();
        assertEq(answer, 50);
        assertEq(roundId, uint80(block.number));
        assertEq(answeredInRound, roundId);
        assertEq(updatedAt, block.timestamp);
        assertEq(startedAt, block.timestamp);
        agg.setLatestAnswer(70);
        assertEq(agg.latestAnswer(), 70);
        assertEq(agg.latestTimestamp(), block.timestamp);
    }
}

contract MetadataReporterTest is Test {
    function testWriteMarketReportNew() public {
        vm.createDir("reports", true);
        KaskadMetadataReporter reporter = new KaskadMetadataReporter();
        MarketReport memory report;
        report.poolAddressesProviderRegistry = makeAddr("registry");
        report.poolAddressesProvider = makeAddr("provider");
        report.poolProxy = makeAddr("poolProxy");
        report.poolImplementation = makeAddr("poolImpl");
        report.poolConfiguratorProxy = makeAddr("configProxy");
        report.poolConfiguratorImplementation = makeAddr("configImpl");
        report.aaveOracle = makeAddr("oracle");
        report.treasury = makeAddr("treasury");
        report.wrappedTokenGateway = makeAddr("gateway");
        report.walletBalanceProvider = makeAddr("wallet");
        report.uiIncentiveDataProvider = makeAddr("uiIncentive");
        report.uiPoolDataProvider = makeAddr("uiPool");
        report.treasuryImplementation = makeAddr("treasuryImpl");
        report.l2Encoder = makeAddr("l2Encoder");
        report.aToken = makeAddr("aToken");
        report.variableDebtToken = makeAddr("vDebt");
        report.emissionManager = makeAddr("emissionManager");
        report.rewardsControllerImplementation = makeAddr("rewardsImpl");
        report.rewardsControllerProxy = makeAddr("rewardsProxy");
        report.aclManager = makeAddr("aclManager");
        report.protocolDataProvider = makeAddr("dataProvider");
        report.paraSwapLiquiditySwapAdapter = makeAddr("swapAdapter");
        report.paraSwapWithdrawSwapAdapter = makeAddr("withdrawAdapter");
        report.defaultInterestRateStrategy = makeAddr("irs");
        report.priceOracleSentinel = makeAddr("sentinel");
        report.configEngine = makeAddr("configEngine");
        report.staticATokenFactoryImplementation = makeAddr(
            "staticFactoryImpl"
        );
        report.staticATokenFactoryProxy = makeAddr("staticFactoryProxy");
        report.staticATokenImplementation = makeAddr("staticATokenImpl");
        report.transparentProxyFactory = makeAddr("proxyFactory");
        report.paraSwapRepayAdapter = makeAddr("repayAdapter");

        reporter.writeJsonReportMarketNew(report);
        reporter.writeJsonReportMarket(report, "prefix-1");
    }
}

contract TokenomicsReporterTest is Test {
    function testWriteTokenomicsReport() public {
        vm.createDir("reports", true);
        KaskadTokenomicsReporter reporter = new KaskadTokenomicsReporter();
        KaskadTokenomicsReporter.TokenomicsContracts memory c;
        c.teamMultisig = makeAddr("teamMultisig");
        c.treasury = makeAddr("treasury");
        c.basket = makeAddr("basket");
        c.emissionVault = makeAddr("vault");
        c.kskd = makeAddr("kskd");
        c.stKskdVault = makeAddr("stk");
        c.supplyAdjustment = makeAddr("supply");
        c.communityVesting = makeAddr("community");
        c.strategy = makeAddr("strategy");
        c.governor = makeAddr("governor");
        c.emissionManager = makeAddr("emission");
        c.rewardsController = makeAddr("rewards");
        c.activityTracker = makeAddr("tracker");
        c.growthPool = makeAddr("growth");
        c.daoSplitter = makeAddr("splitter");

        KaskadTokenomicsReporter.TokenomicsParams memory p;
        p.emissionSplitBps = 5000;
        p.cashflowToVotersBps = 5000;
        p.coreFundingBps = 500;
        p.growthBudget = 1e18;

        reporter.writeJsonReportTokenomics(c, p);
    }
}

contract DeployMockPriceOracleTest is Test {
    function testRunDeployMockPriceOracle() public {
        string memory configPath = "chains/testmock.json";
        string memory json = string(
            abi.encodePacked(
                '{"baseTokenAggregator":"AAA","referenceCurrencyAggregator":"BBB","priceOracle":"0x0000000000000000000000000000000000000000","tokens":{',
                '"AAA":{"address":"0x0000000000000000000000000000000000000001","borrowingEnabled":true,"caps":{"borrowCap":1,"supplyCap":2},"decimals":18,"id":"aaa","interestRateData":{"baseVariableBorrowRate":1,"optimalUsageRatio":2,"variableRateSlope1":3,"variableRateSlope2":4},"priceFeed":"0x0000000000000000000000000000000000000003","reserveFactor":5,"riskParams":{"liquidationBonus":6,"liquidationThreshold":7,"ltv":8},"useVirtualBalance":false},',
                '"BBB":{"address":"0x0000000000000000000000000000000000000002","borrowingEnabled":true,"caps":{"borrowCap":3,"supplyCap":4},"decimals":6,"id":"bbb","interestRateData":{"baseVariableBorrowRate":5,"optimalUsageRatio":6,"variableRateSlope1":7,"variableRateSlope2":8},"priceFeed":"0x0000000000000000000000000000000000000004","reserveFactor":9,"riskParams":{"liquidationBonus":10,"liquidationThreshold":11,"ltv":12},"useVirtualBalance":true}}}'
            )
        );
        vm.writeFile(configPath, json);
        vm.setEnv("CONFIG_NAME", "testmock");
        vm.setEnv("DEPLOYER_KEY", "1");
        DeployMockPriceOracle script = new DeployMockPriceOracle();
        script.run();
    }
}
