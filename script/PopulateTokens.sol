// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Environment} from "./utils/Environment.sol";
import {WIKAS} from "../src/mocks/WIKAS.sol";
import {ERC20Mintable} from "../src/mocks/ERC20Mintable.sol";
import {console} from "forge-std/console.sol";

contract PopulateTokens is Environment {
    function run() external {
        uint256 deployerKey = vm.envUint("DEPLOYER_KEY");
        bool verbose = vm.envOr("VERBOSE", false);

        console.log(
            "[Kaskad] PopulateTokens starting (chainId=%s)",
            block.chainid
        );
        vm.startBroadcast(deployerKey);

        string[] memory symbols = getTokenSymbols();
        address[] memory deployedAddresses = new address[](symbols.length);

        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];

            if (keccak256(bytes(symbol)) == keccak256(bytes("WIKAS"))) {
                WIKAS wikas = new WIKAS();
                deployedAddresses[i] = address(wikas);
                if (verbose) {
                    console.log("WIKAS deployed at:", address(wikas));
                }
            } else {
                TokenConfig memory tokenConfig = getTokenConfig(symbol);
                ERC20Mintable token = new ERC20Mintable(
                    symbol,
                    symbol,
                    tokenConfig.decimals
                );
                deployedAddresses[i] = address(token);
                if (verbose) {
                    console.log(symbol, "deployed at:", address(token));
                }
            }
        }

        vm.stopBroadcast();

        setTokens(symbols, deployedAddresses);

        if (verbose) {
            for (uint256 i = 0; i < symbols.length; i++) {
                console.log(symbols[i], ":", deployedAddresses[i]);
            }
        }
        console.log("Tokens stored");
    }
}
