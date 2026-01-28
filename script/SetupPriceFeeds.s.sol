// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Environment} from "./utils/Environment.sol";
import {MockPriceOracle} from "../src/mocks/MockPriceOracle.sol";
import {console} from "forge-std/console.sol";

contract SetupPriceFeeds is Environment {
    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_KEY");
        bool verbose = vm.envOr("VERBOSE", false);

        console.log(
            "[Kaskad] SetupPriceFeeds starting (chainId=%s)",
            block.chainid
        );
        address priceOracleAddress = getPriceOracle();
        require(priceOracleAddress != address(0), "Price oracle not deployed");

        MockPriceOracle priceOracle = MockPriceOracle(priceOracleAddress);

        vm.startBroadcast(deployerKey);

        string[] memory symbols = getTokenSymbols();
        address[] memory aggregatorAddresses = new address[](symbols.length);

        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (verbose) {
                console.log("Setting up price feed for:", symbol);
            }

            priceOracle.setPrice(tokenConfig.tokenAddress, 0);

            address aggregatorAddress = address(
                priceOracle.aggregators(tokenConfig.tokenAddress)
            );
            aggregatorAddresses[i] = aggregatorAddress;

            if (verbose) {
                console.log(symbol, "aggregator:", aggregatorAddress);
            }
        }

        vm.stopBroadcast();

        setPriceFeeds(symbols, aggregatorAddresses);

        console.log("Price feeds updated");
    }
}
