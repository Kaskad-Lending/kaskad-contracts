// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";

/// @title CoingeckoFFI
/// @notice Fetch token prices via FFI curl to Coingecko API
/// @dev Requires COINGECKO_API_KEY in .env
abstract contract CoingeckoFFI is Script {
    /// @notice Fetch price for a token by Coingecko ID
    /// @param coingeckoId Token ID (e.g., "bitcoin", "ethereum")
    /// @return price Price in USD with 8 decimals
    function fetchPrice(string memory coingeckoId) internal returns (uint256 price) {
        string memory apiKey = vm.envOr("COINGECKO_API_KEY", string("demo"));
        
        string[] memory inputs = new string[](6);
        inputs[0] = "curl";
        inputs[1] = "-s";
        inputs[2] = string.concat(
            "https://api.coingecko.com/api/v3/simple/price?ids=",
            coingeckoId,
            "&vs_currencies=usd&x_cg_demo_api_key=",
            apiKey
        );
        inputs[3] = "|";
        inputs[4] = "jq";
        inputs[5] = string.concat("-r '.", coingeckoId, ".usd // 0'");
        
        // Alternative: use shell script
        string[] memory cmd = new string[](3);
        cmd[0] = "bash";
        cmd[1] = "-c";
        // Use .["key"] syntax for keys with dashes like "usd-coin"
        // Use || echo 0 to handle errors gracefully
        cmd[2] = string.concat(
            "curl -s 'https://api.coingecko.com/api/v3/simple/price?ids=",
            coingeckoId,
            "&vs_currencies=usd&x_cg_demo_api_key=",
            apiKey,
            "' | jq -r '.[\"",
            coingeckoId,
            "\"].usd // 0' 2>/dev/null || echo 0"
        );
        
        bytes memory result = vm.ffi(cmd);
        
        // Parse result (simple float to uint256 with 8 decimals)
        price = _parsePrice(string(result));
        
        console.log("Coingecko price for", coingeckoId, ":", price);
    }
    
    /// @notice Fetch multiple prices at once
    /// @param coingeckoIds Array of token IDs
    /// @return prices Array of prices in USD with 8 decimals
    function fetchPrices(
        string[] memory coingeckoIds
    ) internal returns (uint256[] memory prices) {
        prices = new uint256[](coingeckoIds.length);
        
        // Build comma-separated list
        string memory ids = coingeckoIds[0];
        for (uint256 i = 1; i < coingeckoIds.length; i++) {
            ids = string.concat(ids, ",", coingeckoIds[i]);
        }
        
        string memory apiKey = vm.envOr("COINGECKO_API_KEY", string("demo"));
        
        string[] memory cmd = new string[](3);
        cmd[0] = "bash";
        cmd[1] = "-c";
        cmd[2] = string.concat(
            "curl -s 'https://api.coingecko.com/api/v3/simple/price?ids=",
            ids,
            "&vs_currencies=usd&x_cg_demo_api_key=",
            apiKey,
            "'"
        );
        
        bytes memory result = vm.ffi(cmd);
        string memory jsonResult = string(result);
        
        // Parse each price
        for (uint256 i = 0; i < coingeckoIds.length; i++) {
            prices[i] = _parsePriceFromJson(jsonResult, coingeckoIds[i]);
        }
    }
    
    /// @notice Parse price from simple numeric string
    function _parsePrice(string memory priceStr) internal pure returns (uint256) {
        bytes memory b = bytes(priceStr);
        
        // Skip leading whitespace/newlines
        uint256 start = 0;
        while (start < b.length && (b[start] == 0x20 || b[start] == 0x0a || b[start] == 0x0d)) {
            start++;
        }
        
        uint256 integerPart = 0;
        uint256 decimalPart = 0;
        uint256 decimalPlaces = 0;
        bool afterDecimal = false;
        
        for (uint256 i = start; i < b.length; i++) {
            bytes1 char = b[i];
            
            if (char == ".") {
                afterDecimal = true;
                continue;
            }
            
            if (char >= "0" && char <= "9") {
                uint8 digit = uint8(char) - 48;
                
                if (afterDecimal) {
                    if (decimalPlaces < 8) {
                        decimalPart = decimalPart * 10 + digit;
                        decimalPlaces++;
                    }
                } else {
                    integerPart = integerPart * 10 + digit;
                }
            } else if (char == 0x0a || char == 0x0d || char == 0x20) {
                // End of number
                break;
            }
        }
        
        // Pad decimals to 8 places
        while (decimalPlaces < 8) {
            decimalPart = decimalPart * 10;
            decimalPlaces++;
        }
        
        return integerPart * 1e8 + decimalPart;
    }
    
    /// @notice Parse price for specific token from JSON response
    function _parsePriceFromJson(
        string memory json, 
        string memory tokenId
    ) internal pure returns (uint256) {
        // Simple parser: find "tokenId":{"usd":123.45}
        bytes memory jsonBytes = bytes(json);
        bytes memory idBytes = bytes(tokenId);
        
        // Find token ID
        for (uint256 i = 0; i < jsonBytes.length - idBytes.length; i++) {
            bool found = true;
            for (uint256 j = 0; j < idBytes.length; j++) {
                if (jsonBytes[i + j] != idBytes[j]) {
                    found = false;
                    break;
                }
            }
            
            if (found) {
                // Find "usd": after this
                uint256 searchStart = i + idBytes.length;
                for (uint256 k = searchStart; k < jsonBytes.length - 4; k++) {
                    if (jsonBytes[k] == "u" && jsonBytes[k+1] == "s" && jsonBytes[k+2] == "d") {
                        // Find the number after ":"
                        uint256 numStart = k + 4;
                        while (numStart < jsonBytes.length && jsonBytes[numStart] == " ") {
                            numStart++;
                        }
                        if (jsonBytes[numStart] == ":") {
                            numStart++;
                            while (numStart < jsonBytes.length && jsonBytes[numStart] == " ") {
                                numStart++;
                            }
                        }
                        
                        // Extract number
                        bytes memory numBytes = new bytes(20);
                        uint256 numLen = 0;
                        while (numStart + numLen < jsonBytes.length && numLen < 20) {
                            bytes1 c = jsonBytes[numStart + numLen];
                            if ((c >= "0" && c <= "9") || c == ".") {
                                numBytes[numLen] = c;
                                numLen++;
                            } else {
                                break;
                            }
                        }
                        
                        // Create trimmed bytes
                        bytes memory trimmed = new bytes(numLen);
                        for (uint256 m = 0; m < numLen; m++) {
                            trimmed[m] = numBytes[m];
                        }
                        
                        return _parsePrice(string(trimmed));
                    }
                }
            }
        }
        
        return 0;
    }
}

