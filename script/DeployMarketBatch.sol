// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {Script} from "forge-std/Script.sol";
import "forge-std/StdJson.sol";
import "forge-std/console.sol";

import "@aave-v3-origin/src/deployments/interfaces/IMarketReportTypes.sol";
import {IMetadataReporter} from "@aave-v3-origin/src/deployments/interfaces/IMetadataReporter.sol";
import {DeployUtils} from "@aave-v3-origin/src/deployments/contracts/utilities/DeployUtils.sol";
import {AaveV3BatchOrchestration} from "@aave-v3-origin/src/deployments/projects/aave-v3-batched/AaveV3BatchOrchestration.sol";

import {MarketInput} from "../src/MarketInput.sol";
import {KaskadMetadataReporter} from "./utils/KaskadMetadataReporter.sol";

abstract contract DeployMarketBatch is DeployUtils, MarketInput, Script {
    using stdJson for string;

    uint public DEPLOYER_KEY;

    function run() public virtual {
        DEPLOYER_KEY = vm.envUint("DEPLOYER_KEY");
        bool verbose = vm.envOr("VERBOSE", false);

        address deployer = vm.addr(DEPLOYER_KEY);

        Roles memory roles;
        MarketConfig memory config;
        DeployFlags memory flags;
        MarketReport memory report;

        vm.startBroadcast(DEPLOYER_KEY);

        console.log(
            "[Kaskad] DeployKaskadAaveV3 starting (chainId=%s)",
            block.chainid
        );
        if (verbose) {
            console.log("[actor] deployer: %s", deployer);
        }

        (roles, config, flags, report) = _getMarketInput(deployer);

        _loadWarnings(config, flags);

        report = AaveV3BatchOrchestration.deployAaveV3(
            msg.sender,
            roles,
            config,
            flags,
            report
        );
        vm.stopBroadcast();

        // Write market deployment JSON report at /reports
        KaskadMetadataReporter metadataReporter = KaskadMetadataReporter(
            _deployFromArtifacts(
                "KaskadMetadataReporter.sol:KaskadMetadataReporter"
            )
        );
        string memory reportPath = metadataReporter.writeJsonReportMarketNew(
            report
        );
        console.log("[report] %s", reportPath);
    }

    function _loadWarnings(
        MarketConfig memory config,
        DeployFlags memory flags
    ) internal pure {
        if (config.paraswapAugustusRegistry == address(0)) {
            console.log(
                "Warning: Paraswap Adapters will be skipped at deployment due missing config.paraswapAugustusRegistry"
            );
        }
        if (
            (flags.l2 &&
                (config.l2SequencerUptimeFeed == address(0) ||
                    config.l2PriceOracleSentinelGracePeriod == 0))
        ) {
            console.log(
                "Warning: L2 Sequencer uptime feed wont be set at deployment due missing config.l2SequencerUptimeFeed config.l2PriceOracleSentinelGracePeriod"
            );
        }
        if (
            config.networkBaseTokenPriceInUsdProxyAggregator == address(0) ||
            config.marketReferenceCurrencyPriceInUsdProxyAggregator ==
            address(0)
        ) {
            console.log(
                "Warning: UiPoolDataProvider will be skipped at deployment due missing config.networkBaseTokenPriceInUsdProxyAggregator or config.marketReferenceCurrencyPriceInUsdProxyAggregator"
            );
        }
        if (config.wrappedNativeToken == address(0)) {
            console.log(
                "Warning: WrappedTokenGateway will be skipped at deployment due missing config.wrappedNativeToken"
            );
        }
    }
}
