// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import {MarketConfig, DeployFlags, MarketReport, Roles} from "@aave-v3-origin/src/deployments/inputs/MarketInput.sol";

import {DeployMarketBatch} from "./DeployMarketBatch.sol";
import {MarketInput} from "../src/MarketInput.sol";

import {KaskadMarketInput} from "./KaskadMarketInput.sol";

contract DeployKaskadAaveV3 is DeployMarketBatch, KaskadMarketInput {
    function run() public override(DeployMarketBatch, KaskadMarketInput) {
        KaskadMarketInput.run();
        DeployMarketBatch.run();
    }

    function _getMarketInput(
        address deployer
    )
        internal
        override(MarketInput, KaskadMarketInput)
        returns (
            Roles memory roles,
            MarketConfig memory config,
            DeployFlags memory flags,
            MarketReport memory deployedContracts
        )
    {
        return KaskadMarketInput._getMarketInput(deployer);
    }
}
