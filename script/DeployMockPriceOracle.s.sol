// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Environment} from "./utils/Environment.sol";
import {MockPriceOracle} from "../src/mocks/MockPriceOracle.sol";
import {console} from "forge-std/console.sol";

contract DeployMockPriceOracle is Environment {
    function run() external {
        uint deployerKey = vm.envUint("DEPLOYER_KEY");
        bool verbose = vm.envOr("VERBOSE", false);

        console.log(
            "[Kaskad] DeployMockPriceOracle starting (chainId=%s)",
            block.chainid
        );
        vm.startBroadcast(deployerKey);

        address mockPriceOracle = address(new MockPriceOracle());

        if (verbose) {
            console.log("MockPriceOracle deployed at", mockPriceOracle);
        }
        vm.stopBroadcast();

        setPriceOracle(mockPriceOracle);
        console.log("Price oracle stored");
    }
}
