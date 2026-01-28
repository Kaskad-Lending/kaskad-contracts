// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IUniswapV2Factory} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Factory.sol";
import {IUniswapV2Pair} from "@uniswap/v2-core/contracts/interfaces/IUniswapV2Pair.sol";
import {IUniswapV2Router02} from "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol";

/// @title UniswapV2Deployer
/// @notice Utility for deploying UniswapV2 router with patched init hash for local testing
/// @dev On mainnet/L2, use external factory address instead
abstract contract UniswapV2Deployer is Script {
    // Original init code hash from UniswapV2Library
    // https://github.com/Uniswap/v2-periphery/blob/master/contracts/libraries/UniswapV2Library.sol#L24
    bytes32 constant ORIGINAL_INIT_HASH = hex"96e8ac4277198ff8b6f785478aa9a39f403cb768dd02cbee326c3e7da348845f";

    /// @notice Deploy UniswapV2Router02 with patched init hash for local testing
    /// @param _factory UniswapV2Factory address
    /// @param _weth WETH address
    /// @return router Deployed router interface
    function deployRouter(
        IUniswapV2Factory _factory,
        address _weth
    ) internal returns (IUniswapV2Router02 router) {
        // Get pair bytecode to compute actual init hash
        bytes memory pairCode = vm.getCode("out/UniswapV2Pair.sol/UniswapV2Pair.json");
        bytes32 actualInitHash = keccak256(pairCode);
        
        console.log("Pair Init Code Hash:");
        console.logBytes32(actualInitHash);

        // Get router bytecode
        bytes memory routerCode = vm.getCode("out/UniswapV2Router02.sol/UniswapV2Router02.json");
        
        // Patch the init hash in router bytecode
        bytes memory patchedRouter = replaceHash(
            routerCode,
            ORIGINAL_INIT_HASH,
            actualInitHash
        );

        // Encode constructor args and deploy
        bytes memory bytecode = abi.encodePacked(
            patchedRouter,
            abi.encode(address(_factory), _weth)
        );

        address routerAddr;
        assembly {
            routerAddr := create(0, add(bytecode, 32), mload(bytecode))
        }
        
        require(routerAddr != address(0), "Router deployment failed");
        console.log("UniswapV2Router02 deployed at:", routerAddr);
        
        router = IUniswapV2Router02(routerAddr);
    }

    /// @notice Deploy UniswapV2Factory
    /// @param feeToSetter Address that can set feeTo
    /// @return factory Deployed factory interface
    function deployFactory(address feeToSetter) internal returns (IUniswapV2Factory factory) {
        bytes memory factoryCode = vm.getCode("out/UniswapV2Factory.sol/UniswapV2Factory.json");
        bytes memory bytecode = abi.encodePacked(
            factoryCode,
            abi.encode(feeToSetter)
        );

        address factoryAddr;
        assembly {
            factoryAddr := create(0, add(bytecode, 32), mload(bytecode))
        }
        
        require(factoryAddr != address(0), "Factory deployment failed");
        console.log("UniswapV2Factory deployed at:", factoryAddr);
        
        factory = IUniswapV2Factory(factoryAddr);
    }
    
    /// @notice Create a pair for two tokens
    /// @param _factory Factory to create pair on
    /// @param tokenA First token
    /// @param tokenB Second token
    /// @return pair Created pair interface
    function createPair(
        IUniswapV2Factory _factory,
        address tokenA,
        address tokenB
    ) internal returns (IUniswapV2Pair pair) {
        address pairAddr = _factory.createPair(tokenA, tokenB);
        console.log("Pair created:", pairAddr);
        pair = IUniswapV2Pair(pairAddr);
    }

    /// @notice Replace bytes32 pattern in bytecode
    /// @param code Original bytecode
    /// @param originalHash Pattern to find
    /// @param newHash Replacement pattern
    /// @return result Patched bytecode
    function replaceHash(
        bytes memory code,
        bytes32 originalHash,
        bytes32 newHash
    ) public pure returns (bytes memory) {
        uint256 patternLength = 32;

        if (code.length < patternLength) {
            return code;
        }

        bytes memory pattern = abi.encodePacked(originalHash);

        // Count occurrences
        uint256 occurrences = 0;
        for (uint256 i = 0; i <= code.length - patternLength; i++) {
            bool found = true;
            for (uint256 j = 0; j < patternLength; j++) {
                if (code[i + j] != pattern[j]) {
                    found = false;
                    break;
                }
            }
            if (found) {
                occurrences++;
                i += patternLength - 1;
            }
        }

        if (occurrences == 0) {
            return code;
        }

        bytes memory result = new bytes(code.length);
        bytes memory replacement = abi.encodePacked(newHash);

        uint256 srcIndex = 0;
        uint256 dstIndex = 0;

        while (srcIndex < code.length) {
            bool found = true;
            if (srcIndex <= code.length - patternLength) {
                for (uint256 j = 0; j < patternLength; j++) {
                    if (code[srcIndex + j] != pattern[j]) {
                        found = false;
                        break;
                    }
                }
            } else {
                found = false;
            }

            if (found) {
                for (uint256 j = 0; j < patternLength; j++) {
                    result[dstIndex + j] = replacement[j];
                }
                srcIndex += patternLength;
                dstIndex += patternLength;
            } else {
                result[dstIndex] = code[srcIndex];
                srcIndex++;
                dstIndex++;
            }
        }

        return result;
    }
}

