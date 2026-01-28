// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {PopulateTokens} from "../../script/PopulateTokens.sol";
import {MintTokens} from "../../script/MintTokens.s.sol";
import {SetupPriceFeeds} from "../../script/SetupPriceFeeds.s.sol";
import {Environment} from "../../script/utils/Environment.sol";
import {MockPriceOracle} from "../../src/mocks/MockPriceOracle.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
import {WIKAS} from "../../src/mocks/WIKAS.sol";

contract EnvReader is Environment {
    function tokenCfg(string memory symbol) external view returns (TokenConfig memory) {
        return getTokenConfig(symbol);
    }
}

contract EnvWriter is Environment {
    function setPrice(address priceOracle) external {
        setPriceOracle(priceOracle);
    }
}

contract ScriptDeployCoverageTest is Test {
    function setUp() public {}

    function _writeBaseConfig(string memory cfgName, address priceOracle) internal {
        string memory configPath = string.concat("chains/", cfgName, ".json");
        string memory json = string(
            abi.encodePacked(
                '{"baseTokenAggregator":"AAA","priceOracle":"',
                vm.toString(priceOracle),
                '","referenceCurrencyAggregator":"BBB","tokens":{',
                '"AAA":{"address":"0x0000000000000000000000000000000000000000","borrowingEnabled":true,"caps":{"borrowCap":1,"supplyCap":2},"decimals":18,"id":"aaa","interestRateData":{"baseVariableBorrowRate":1,"optimalUsageRatio":2,"variableRateSlope1":3,"variableRateSlope2":4},"priceFeed":"0x0000000000000000000000000000000000000003","reserveFactor":5,"riskParams":{"liquidationBonus":6,"liquidationThreshold":7,"ltv":8},"useVirtualBalance":false},',
                '"WIKAS":{"address":"0x0000000000000000000000000000000000000000","borrowingEnabled":true,"caps":{"borrowCap":3,"supplyCap":4},"decimals":18,"id":"wikas","interestRateData":{"baseVariableBorrowRate":5,"optimalUsageRatio":6,"variableRateSlope1":7,"variableRateSlope2":8},"priceFeed":"0x0000000000000000000000000000000000000004","reserveFactor":9,"riskParams":{"liquidationBonus":10,"liquidationThreshold":11,"ltv":12},"useVirtualBalance":true}}}'
            )
        );
        vm.writeFile(configPath, json);
    }

    function testPopulateTokensUpdatesConfig() public {
        MockPriceOracle oracle = new MockPriceOracle();
        vm.setEnv("CONFIG_NAME", "script-test-populate");
        _writeBaseConfig("script-test-populate", address(oracle));
        EnvWriter writer = new EnvWriter();
        writer.setPrice(address(oracle));
        vm.setEnv("DEPLOYER_KEY", "1");
        PopulateTokens script = new PopulateTokens();
        script.run();
        EnvReader reader = new EnvReader();
        Environment.TokenConfig memory a = reader.tokenCfg("AAA");
        Environment.TokenConfig memory w = reader.tokenCfg("WIKAS");
        assertTrue(a.tokenAddress != address(0));
        assertTrue(w.tokenAddress != address(0));
    }

    function testSetupPriceFeedsSetsAggregators() public {
        MockPriceOracle oracle = new MockPriceOracle();
        oracle.grantRole(oracle.OPERATOR_ROLE(), vm.addr(1));
        vm.setEnv("CONFIG_NAME", "script-test-setup");
        _writeBaseConfig("script-test-setup", address(oracle));
        EnvWriter writer = new EnvWriter();
        writer.setPrice(address(oracle));
        vm.setEnv("DEPLOYER_KEY", "1");
        new PopulateTokens().run();
        new SetupPriceFeeds().run();
        EnvReader reader = new EnvReader();
        Environment.TokenConfig memory a = reader.tokenCfg("AAA");
        address agg = address(oracle.aggregators(a.tokenAddress));
        assertTrue(agg != address(0));
    }
}

