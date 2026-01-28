// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.13;

import {
    MetadataReporter
} from "@aave-v3-origin/src/deployments/contracts/utilities/MetadataReporter.sol";
import {
    MarketReport
} from "@aave-v3-origin/src/deployments/interfaces/IMarketReportTypes.sol";
import {Vm} from "forge-std/Vm.sol";

contract KaskadMetadataReporter is MetadataReporter {
    Vm private constant vm =
        Vm(address(bytes20(uint160(uint256(keccak256("hevm cheat code"))))));

    string public prefix;

    function writeJsonReportMarket(
        MarketReport memory report,
        string memory _prefix
    ) external returns (string memory) {
        prefix = _prefix;
        return this.writeJsonReportMarketNew(report);
    }

    function writeJsonReportMarketNew(
        MarketReport memory report
    ) public returns (string memory) {
        string memory factoryV3Commit;
        string memory factoryV3Branch;

        (factoryV3Commit, factoryV3Branch) = _getGitModuleVersionLocal();

        string memory reportFileName;

        if (block.chainid == 31337) {
            reportFileName = "local-market-deployment.json";
        } else {
            string memory timestamp = _getTimestampLocal();
            reportFileName = string.concat(
                vm.toString(block.chainid),
                timestamp,
                "-market-deployment.json"
            );
        }

        string memory jsonReport = "market-report";

        vm.serializeString(
            jsonReport,
            "aave-v3-factory-commit",
            factoryV3Commit
        );
        vm.serializeString(
            jsonReport,
            "aave-v3-factory-branch",
            factoryV3Branch
        );
        vm.serializeAddress(
            jsonReport,
            "poolAddressesProviderRegistry",
            report.poolAddressesProviderRegistry
        );
        vm.serializeAddress(
            jsonReport,
            "poolAddressesProvider",
            report.poolAddressesProvider
        );
        vm.serializeAddress(jsonReport, "poolProxy", report.poolProxy);

        vm.serializeAddress(
            jsonReport,
            "poolImplementation",
            report.poolImplementation
        );
        vm.serializeAddress(
            jsonReport,
            "poolConfiguratorProxy",
            report.poolConfiguratorProxy
        );
        vm.serializeAddress(
            jsonReport,
            "poolConfiguratorImplementation",
            report.poolConfiguratorImplementation
        );

        vm.serializeAddress(jsonReport, "aaveOracle", report.aaveOracle);

        vm.serializeAddress(jsonReport, "treasury", report.treasury);

        vm.serializeAddress(
            jsonReport,
            "wrappedTokenGateway",
            report.wrappedTokenGateway
        );
        vm.serializeAddress(
            jsonReport,
            "walletBalanceProvider",
            report.walletBalanceProvider
        );
        vm.serializeAddress(
            jsonReport,
            "uiIncentiveDataProvider",
            report.uiIncentiveDataProvider
        );
        vm.serializeAddress(
            jsonReport,
            "uiPoolDataProvider",
            report.uiPoolDataProvider
        );
        vm.serializeAddress(
            jsonReport,
            "treasuryImplementation",
            report.treasuryImplementation
        );
        vm.serializeAddress(jsonReport, "l2Encoder", report.l2Encoder);
        vm.serializeAddress(jsonReport, "aToken", report.aToken);
        vm.serializeAddress(
            jsonReport,
            "variableDebtToken",
            report.variableDebtToken
        );
        vm.serializeAddress(
            jsonReport,
            "emissionManager",
            report.emissionManager
        );
        vm.serializeAddress(
            jsonReport,
            "rewardsControllerImplementation",
            report.rewardsControllerImplementation
        );
        vm.serializeAddress(
            jsonReport,
            "rewardsControllerProxy",
            report.rewardsControllerProxy
        );
        vm.serializeAddress(jsonReport, "aclManager", report.aclManager);
        vm.serializeAddress(
            jsonReport,
            "protocolDataProvider",
            report.protocolDataProvider
        );

        vm.serializeAddress(
            jsonReport,
            "paraSwapLiquiditySwapAdapter",
            report.paraSwapLiquiditySwapAdapter
        );
        vm.serializeAddress(
            jsonReport,
            "paraSwapWithdrawSwapAdapter",
            report.paraSwapWithdrawSwapAdapter
        );
        vm.serializeAddress(
            jsonReport,
            "defaultInterestRateStrategy",
            report.defaultInterestRateStrategy
        );
        vm.serializeAddress(
            jsonReport,
            "priceOracleSentinel",
            report.priceOracleSentinel
        );
        vm.serializeAddress(jsonReport, "configEngine", report.configEngine);
        vm.serializeAddress(
            jsonReport,
            "staticATokenFactoryImplementation",
            report.staticATokenFactoryImplementation
        );
        vm.serializeAddress(
            jsonReport,
            "staticATokenFactoryProxy",
            report.staticATokenFactoryProxy
        );
        vm.serializeAddress(
            jsonReport,
            "staticATokenImplementation",
            report.staticATokenImplementation
        );
        vm.serializeAddress(
            jsonReport,
            "transparentProxyFactory",
            report.transparentProxyFactory
        );

        string memory output = vm.serializeAddress(
            jsonReport,
            "paraSwapRepayAdapter",
            report.paraSwapRepayAdapter
        );

        string memory path = string.concat("./reports/", reportFileName);
        vm.createDir("./reports", true);
        vm.writeJson(output, path);
        return path;
    }

    function _getGitModuleVersionLocal()
        internal
        pure
        returns (string memory commit, string memory branch)
    {
        return ("", "");
    }

    function _getTimestampLocal() internal pure returns (string memory result) {
        return "0";
    }
}
