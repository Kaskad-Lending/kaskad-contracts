// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {stdJson} from "forge-std/StdJson.sol";
import {Script} from "forge-std/Script.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";

contract Environment is Script {
    using stdJson for string;
    using Strings for string;

    string constant DEFAULT_CONFIG_NAME = "local";

    struct RiskParams {
        uint256 ltv;
        uint256 liquidationThreshold;
        uint256 liquidationBonus;
    }

    struct Caps {
        uint256 supplyCap;
        uint256 borrowCap;
    }

    struct InterestRateData {
        uint256 optimalUsageRatio;
        uint256 baseVariableBorrowRate;
        uint256 variableRateSlope1;
        uint256 variableRateSlope2;
    }

    struct TokenConfig {
        string id;
        address tokenAddress;
        address priceFeed;
        RiskParams riskParams;
        Caps caps;
        uint8 decimals;
        uint256 reserveFactor;
        bool borrowingEnabled;
        bool useVirtualBalance;
        InterestRateData interestRateData;
    }

    struct EnvironmentConfig {
        string baseTokenAggregator;
        string referenceCurrencyAggregator;
        address priceOracle;
        mapping(string => TokenConfig) tokens;
    }

    EnvironmentConfig public env;
    string[] public tokenSymbols;
    string private configPath;

    constructor() {
        string memory configName = vm.envOr("CONFIG_NAME", DEFAULT_CONFIG_NAME);

        configPath = string.concat("chains/", configName, ".json");
        string memory configJson = vm.readFile(configPath);

        env.baseTokenAggregator = configJson.readString(".baseTokenAggregator");
        env.referenceCurrencyAggregator = configJson.readString(
            ".referenceCurrencyAggregator"
        );

        string memory priceOracleStr = configJson.readString(".priceOracle");
        env.priceOracle = keccak256(bytes(priceOracleStr)) ==
            keccak256(bytes("0x"))
            ? address(0)
            : configJson.readAddress(".priceOracle");

        string[] memory symbols = vm.parseJsonKeys(configJson, ".tokens");
        tokenSymbols = symbols;

        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            string memory tokenPath = string.concat(".tokens.", symbol);

            TokenConfig memory tokenConfig;
            tokenConfig.id = configJson.readString(
                string.concat(tokenPath, ".id")
            );
            string memory addressStr = configJson.readString(
                string.concat(tokenPath, ".address")
            );
            tokenConfig.tokenAddress = keccak256(bytes(addressStr)) ==
                keccak256(bytes("0x"))
                ? address(0)
                : configJson.readAddress(string.concat(tokenPath, ".address"));

            string memory priceFeedStr = configJson.readString(
                string.concat(tokenPath, ".priceFeed")
            );
            tokenConfig.priceFeed = keccak256(bytes(priceFeedStr)) ==
                keccak256(bytes("0x"))
                ? address(0)
                : configJson.readAddress(
                    string.concat(tokenPath, ".priceFeed")
                );

            tokenConfig.riskParams.ltv = configJson.readUint(
                string.concat(tokenPath, ".riskParams.ltv")
            );
            tokenConfig.riskParams.liquidationThreshold = configJson.readUint(
                string.concat(tokenPath, ".riskParams.liquidationThreshold")
            );
            tokenConfig.riskParams.liquidationBonus = configJson.readUint(
                string.concat(tokenPath, ".riskParams.liquidationBonus")
            );

            tokenConfig.caps.supplyCap = configJson.readUint(
                string.concat(tokenPath, ".caps.supplyCap")
            );
            tokenConfig.caps.borrowCap = configJson.readUint(
                string.concat(tokenPath, ".caps.borrowCap")
            );

            tokenConfig.decimals = uint8(
                configJson.readUint(string.concat(tokenPath, ".decimals"))
            );
            tokenConfig.reserveFactor = configJson.readUint(
                string.concat(tokenPath, ".reserveFactor")
            );
            tokenConfig.borrowingEnabled = configJson.readBool(
                string.concat(tokenPath, ".borrowingEnabled")
            );
            tokenConfig.useVirtualBalance = configJson.readBool(
                string.concat(tokenPath, ".useVirtualBalance")
            );

            tokenConfig.interestRateData.optimalUsageRatio = configJson
                .readUint(
                    string.concat(
                        tokenPath,
                        ".interestRateData.optimalUsageRatio"
                    )
                );
            tokenConfig.interestRateData.baseVariableBorrowRate = configJson
                .readUint(
                    string.concat(
                        tokenPath,
                        ".interestRateData.baseVariableBorrowRate"
                    )
                );
            tokenConfig.interestRateData.variableRateSlope1 = configJson
                .readUint(
                    string.concat(
                        tokenPath,
                        ".interestRateData.variableRateSlope1"
                    )
                );
            tokenConfig.interestRateData.variableRateSlope2 = configJson
                .readUint(
                    string.concat(
                        tokenPath,
                        ".interestRateData.variableRateSlope2"
                    )
                );

            env.tokens[symbol] = tokenConfig;
        }
    }

    function getTokenConfig(
        string memory symbol
    ) public view returns (TokenConfig memory) {
        return env.tokens[symbol];
    }

    function getTokenSymbols() public view returns (string[] memory) {
        return tokenSymbols;
    }

    function getBaseTokenAddress() public view returns (address) {
        return env.tokens[env.baseTokenAggregator].tokenAddress;
    }

    function getReferenceCurrencyAddress() public view returns (address) {
        return env.tokens[env.referenceCurrencyAggregator].tokenAddress;
    }

    function getPriceOracle() public view returns (address) {
        return env.priceOracle;
    }

    function setPriceOracle(address priceOracle) public {
        env.priceOracle = priceOracle;
        _updateConfig();
    }

    function setTokens(
        string[] memory symbols,
        address[] memory tokenAddresses
    ) public {
        require(
            symbols.length == tokenAddresses.length,
            "Arrays length mismatch"
        );

        for (uint256 i = 0; i < symbols.length; i++) {
            env.tokens[symbols[i]].tokenAddress = tokenAddresses[i];
        }

        _updateConfig();
    }

    function setPriceFeeds(
        string[] memory symbols,
        address[] memory priceFeeds
    ) public {
        require(symbols.length == priceFeeds.length, "Arrays length mismatch");

        for (uint256 i = 0; i < symbols.length; i++) {
            env.tokens[symbols[i]].priceFeed = priceFeeds[i];
        }

        _updateConfig();
    }

    function _updateConfig() private {
        string memory json;

        json = vm.serializeString(
            "root",
            "baseTokenAggregator",
            env.baseTokenAggregator
        );
        json = vm.serializeString(
            "root",
            "referenceCurrencyAggregator",
            env.referenceCurrencyAggregator
        );
        json = vm.serializeAddress("root", "priceOracle", env.priceOracle);

        string memory tokensJson;
        for (uint256 i = 0; i < tokenSymbols.length; i++) {
            string memory symbol = tokenSymbols[i];
            TokenConfig memory tokenConfig = env.tokens[symbol];

            string memory riskJson;
            riskJson = vm.serializeUint(
                "riskParams",
                "ltv",
                tokenConfig.riskParams.ltv
            );
            riskJson = vm.serializeUint(
                "riskParams",
                "liquidationThreshold",
                tokenConfig.riskParams.liquidationThreshold
            );
            riskJson = vm.serializeUint(
                "riskParams",
                "liquidationBonus",
                tokenConfig.riskParams.liquidationBonus
            );

            string memory capsJson;
            capsJson = vm.serializeUint(
                "caps",
                "supplyCap",
                tokenConfig.caps.supplyCap
            );
            capsJson = vm.serializeUint(
                "caps",
                "borrowCap",
                tokenConfig.caps.borrowCap
            );

            string memory rateJson;
            rateJson = vm.serializeUint(
                "interestRateData",
                "optimalUsageRatio",
                tokenConfig.interestRateData.optimalUsageRatio
            );
            rateJson = vm.serializeUint(
                "interestRateData",
                "baseVariableBorrowRate",
                tokenConfig.interestRateData.baseVariableBorrowRate
            );
            rateJson = vm.serializeUint(
                "interestRateData",
                "variableRateSlope1",
                tokenConfig.interestRateData.variableRateSlope1
            );
            rateJson = vm.serializeUint(
                "interestRateData",
                "variableRateSlope2",
                tokenConfig.interestRateData.variableRateSlope2
            );

            string memory tokenJson;
            tokenJson = vm.serializeString(symbol, "id", tokenConfig.id);
            tokenJson = vm.serializeAddress(
                symbol,
                "address",
                tokenConfig.tokenAddress
            );
            tokenJson = vm.serializeAddress(
                symbol,
                "priceFeed",
                tokenConfig.priceFeed
            );
            tokenJson = vm.serializeString(symbol, "riskParams", riskJson);
            tokenJson = vm.serializeString(symbol, "caps", capsJson);
            tokenJson = vm.serializeUint(
                symbol,
                "decimals",
                tokenConfig.decimals
            );
            tokenJson = vm.serializeUint(
                symbol,
                "reserveFactor",
                tokenConfig.reserveFactor
            );
            tokenJson = vm.serializeBool(
                symbol,
                "borrowingEnabled",
                tokenConfig.borrowingEnabled
            );
            tokenJson = vm.serializeBool(
                symbol,
                "useVirtualBalance",
                tokenConfig.useVirtualBalance
            );
            tokenJson = vm.serializeString(
                symbol,
                "interestRateData",
                rateJson
            );

            tokensJson = vm.serializeString("tokens", symbol, tokenJson);
        }

        json = vm.serializeString("root", "tokens", tokensJson);
        vm.writeFile(configPath, json);
    }

    // ============ Deployment Reports ============

    struct AaveDeployment {
        address poolProxy;
        address poolAddressesProvider;
        address poolConfigurator;
        address aaveOracle;
        address treasury;
    }

    struct TokenomicsDeployment {
        address kskd;
        address governor;
        address strategy;
        address stKskdVault;
        address rewardsController;
        address activityTracker;
        address emissionVault;
        address emissionManager;
        address teamMultisig;
        address treasury;
        address supplyAdjustment;
        address growthPool;
        address communityVesting;
        address daoSplitter;
    }

    function loadAaveDeployment() internal view returns (AaveDeployment memory d) {
        string memory report = vm.readFile("reports/local-market-deployment.json");
        d.poolProxy = vm.parseJsonAddress(report, ".poolProxy");
        d.poolAddressesProvider = vm.parseJsonAddress(report, ".poolAddressesProvider");
        d.poolConfigurator = vm.parseJsonAddress(report, ".poolConfiguratorProxy");
        d.aaveOracle = vm.parseJsonAddress(report, ".aaveOracle");
        d.treasury = vm.parseJsonAddress(report, ".treasury");
    }

    function loadTokenomicsDeployment() internal view returns (TokenomicsDeployment memory d) {
        string memory report = vm.readFile("reports/local-kaskad-tokenomics.json");
        d.kskd = vm.parseJsonAddress(report, ".kskd");
        d.governor = vm.parseJsonAddress(report, ".governor");
        d.strategy = vm.parseJsonAddress(report, ".strategy");
        d.stKskdVault = vm.parseJsonAddress(report, ".stKskdVault");
        d.rewardsController = vm.parseJsonAddress(report, ".rewardsController");
        d.activityTracker = vm.parseJsonAddress(report, ".activityTracker");
        d.emissionVault = vm.parseJsonAddress(report, ".emissionVault");
        d.emissionManager = vm.parseJsonAddress(report, ".emissionManager");
        d.teamMultisig = vm.parseJsonAddress(report, ".teamMultisig");
        d.treasury = vm.parseJsonAddress(report, ".treasury");
        d.supplyAdjustment = vm.parseJsonAddress(report, ".supplyAdjustment");
        d.growthPool = vm.parseJsonAddress(report, ".growthPool");
        d.communityVesting = vm.parseJsonAddress(report, ".communityVesting");
        d.daoSplitter = vm.parseJsonAddress(report, ".daoSplitter");
    }

    function hasAaveDeployment() internal view returns (bool) {
        return vm.isFile("reports/local-market-deployment.json");
    }

    function hasTokenomicsDeployment() internal view returns (bool) {
        return vm.isFile("reports/local-kaskad-tokenomics.json");
    }
}
