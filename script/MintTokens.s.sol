// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Environment} from "./utils/Environment.sol";
import {ERC20Mintable} from "../src/mocks/ERC20Mintable.sol";
import {WIKAS} from "../src/mocks/WIKAS.sol";
import {console} from "forge-std/console.sol";

contract MintTokens is Environment {
    function run() external {
        uint256[] memory userKeys = vm.envUint("USER_KEYS", ",");
        uint256 amt = vm.envUint("AMOUNT");
        bool verbose = vm.envOr("VERBOSE", false);

        string[] memory symbols = getTokenSymbols();

        console.log(
            "[Kaskad] MintTokens starting (chainId=%s)",
            block.chainid
        );
        for (uint256 i = 0; i < userKeys.length; i++) {
            uint256 key = userKeys[i];
            address user = vm.addr(key);
            uint256 nativeAmount = amt * 10 * 10 ** 18;
            vm.deal(user, nativeAmount);

            vm.startBroadcast(key);

            for (uint256 j = 0; j < symbols.length; j++) {
                string memory sym = symbols[j];
                TokenConfig memory cfg = getTokenConfig(sym);

                if (cfg.tokenAddress == address(0)) continue;

                uint256 amount = amt * (10 ** cfg.decimals);

                if (keccak256(bytes(sym)) == keccak256(bytes("WIKAS"))) {
                    WIKAS(payable(cfg.tokenAddress)).deposit{value: amount}();
                } else {
                    ERC20Mintable(cfg.tokenAddress).mint(user, amount);
                }
            }

            vm.stopBroadcast();

            if (verbose) {
                console.log("Minted tokens for:", user);
            }
        }
        console.log("Minting complete");
    }
}
