// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Environment} from "../../../script/utils/Environment.sol";
import {ConfiguratorInputTypes} from "@aave-v3-origin/src/contracts/protocol/libraries/types/ConfiguratorInputTypes.sol";
import {IPoolConfigurator} from "@aave-v3-origin/src/contracts/interfaces/IPoolConfigurator.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {IERC20Detailed} from "@aave-v3-origin/src/contracts/dependencies/openzeppelin/contracts/IERC20Detailed.sol";
import {DataTypes} from "@aave-v3-origin/src/contracts/protocol/libraries/types/DataTypes.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IDefaultInterestRateStrategyV2} from "@aave-v3-origin/src/contracts/interfaces/IDefaultInterestRateStrategyV2.sol";
import {console} from "forge-std/console.sol";
import {stdJson} from "forge-std/StdJson.sol";

struct MarketInfra {
    address poolConfiguratorProxy;
    address aaveOracle;
    address treasury;
    address aToken;
    address vToken;
    address interestRateStrategy;
    address poolAddressesProvider;
    address rewardsControllerProxy;
}

contract KaskadMarketConfig is Environment {
    using stdJson for string;

    MarketInfra public marketInfra;
    IPool public pool;

    function run() public virtual {
        string memory reportPath = vm.envString("REPORT_PATH");
        uint256 adminKey = vm.envUint("DEPLOYER_KEY");

        readInfra(reportPath);

        require(
            marketInfra.poolConfiguratorProxy != address(0),
            "Pool configurator address not set"
        );

        require(marketInfra.aaveOracle != address(0), "Oracle address not set");

        require(marketInfra.treasury != address(0), "Treasury address not set");

        require(
            marketInfra.aToken != address(0),
            "aToken implementation address not set"
        );

        require(
            marketInfra.vToken != address(0),
            "Variable debt token implementation address not set"
        );

        require(
            marketInfra.interestRateStrategy != address(0),
            "Interest rate strategy address not set"
        );

        require(getTokenSymbols().length > 0, "No tokens found");

        IPoolAddressesProvider addressesProvider = IPoolAddressesProvider(
            marketInfra.poolAddressesProvider
        );

        pool = IPool(addressesProvider.getPool());

        IPoolConfigurator configurator = IPoolConfigurator(
            marketInfra.poolConfiguratorProxy
        );

        IAaveOracle oracle = IAaveOracle(marketInfra.aaveOracle);

        initializeReserves(configurator, adminKey);

        configureRiskParameters(configurator, adminKey);

        setPriceSources(oracle, adminKey);

        setSupplyAndBorrowCaps(configurator, adminKey);

        configureAdditionalSettings(configurator, adminKey);
    }

    function readInfra(string memory reportPath) public virtual {
        string memory jsonConfig = vm.readFile(reportPath);

        marketInfra.poolConfiguratorProxy = jsonConfig.readAddress(
            ".poolConfiguratorProxy"
        );

        marketInfra.aaveOracle = jsonConfig.readAddress(".aaveOracle");

        marketInfra.treasury = jsonConfig.readAddress(".treasury");

        marketInfra.aToken = jsonConfig.readAddress(".aToken");

        marketInfra.vToken = jsonConfig.readAddress(".variableDebtToken");

        marketInfra.interestRateStrategy = jsonConfig.readAddress(
            ".defaultInterestRateStrategy"
        );

        marketInfra.poolAddressesProvider = jsonConfig.readAddress(
            ".poolAddressesProvider"
        );

        marketInfra.rewardsControllerProxy = jsonConfig.readAddress(
            ".rewardsControllerProxy"
        );
    }

    function initializeReserves(
        IPoolConfigurator configurator,
        uint256 adminKey
    ) internal {
        string[] memory symbols = getTokenSymbols();
        ConfiguratorInputTypes.InitReserveInput[]
            memory inputReserves = new ConfiguratorInputTypes.InitReserveInput[](
                symbols.length
            );

        uint inputReservesLength;

        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;
            if (
                pool.getReserveData(tokenConfig.tokenAddress).aTokenAddress !=
                address(0)
            ) {
                continue;
            }

            inputReserves[inputReservesLength] = ConfiguratorInputTypes
                .InitReserveInput({
                    aTokenImpl: marketInfra.aToken,
                    variableDebtTokenImpl: marketInfra.vToken,
                    useVirtualBalance: tokenConfig.useVirtualBalance,
                    interestRateStrategyAddress: marketInfra
                        .interestRateStrategy,
                    underlyingAsset: tokenConfig.tokenAddress,
                    treasury: marketInfra.treasury,
                    incentivesController: marketInfra.rewardsControllerProxy,
                    aTokenName: string.concat("Kaskad ", symbol),
                    aTokenSymbol: string.concat("ka", symbol),
                    variableDebtTokenName: string.concat(
                        "Kaskad Variable Debt ",
                        symbol
                    ),
                    variableDebtTokenSymbol: string.concat("v", symbol),
                    params: bytes(""),
                    interestRateData: abi.encode(
                        IDefaultInterestRateStrategyV2.InterestRateData({
                            optimalUsageRatio: uint16(
                                tokenConfig.interestRateData.optimalUsageRatio
                            ),
                            baseVariableBorrowRate: uint32(
                                tokenConfig
                                    .interestRateData
                                    .baseVariableBorrowRate
                            ),
                            variableRateSlope1: uint32(
                                tokenConfig.interestRateData.variableRateSlope1
                            ),
                            variableRateSlope2: uint32(
                                tokenConfig.interestRateData.variableRateSlope2
                            )
                        })
                    )
                });

            inputReservesLength++;
        }

        ConfiguratorInputTypes.InitReserveInput[]
            memory finalInputReserves = new ConfiguratorInputTypes.InitReserveInput[](
                inputReservesLength
            );

        for (uint256 i = 0; i < inputReservesLength; i++) {
            finalInputReserves[i] = inputReserves[i];
        }

        vm.startBroadcast(adminKey);
        configurator.initReserves(finalInputReserves);
        vm.stopBroadcast();
    }

    function configureRiskParameters(
        IPoolConfigurator configurator,
        uint256 adminKey
    ) internal {
        vm.startBroadcast(adminKey);

        string[] memory symbols = getTokenSymbols();
        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;
            if (
                pool.getReserveData(tokenConfig.tokenAddress).aTokenAddress ==
                address(0)
            ) {
                continue;
            }

            configurator.configureReserveAsCollateral(
                tokenConfig.tokenAddress,
                tokenConfig.riskParams.ltv,
                tokenConfig.riskParams.liquidationThreshold,
                tokenConfig.riskParams.liquidationBonus
            );
        }

        vm.stopBroadcast();
    }

    function setPriceSources(IAaveOracle oracle, uint256 adminKey) internal {
        string[] memory symbols = getTokenSymbols();
        address[] memory assets = new address[](symbols.length);
        address[] memory sources = new address[](symbols.length);

        uint256 validTokens = 0;
        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;

            assets[validTokens] = tokenConfig.tokenAddress;
            sources[validTokens] = tokenConfig.priceFeed;
            validTokens++;
        }

        address[] memory finalAssets = new address[](validTokens);
        address[] memory finalSources = new address[](validTokens);

        for (uint256 i = 0; i < validTokens; i++) {
            finalAssets[i] = assets[i];
            finalSources[i] = sources[i];
        }

        vm.startBroadcast(adminKey);
        oracle.setAssetSources(finalAssets, finalSources);
        vm.stopBroadcast();
    }

    function setSupplyAndBorrowCaps(
        IPoolConfigurator configurator,
        uint256 adminKey
    ) internal {
        vm.startBroadcast(adminKey);

        string[] memory symbols = getTokenSymbols();
        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;
            if (
                pool.getReserveData(tokenConfig.tokenAddress).aTokenAddress ==
                address(0)
            ) {
                continue;
            }

            configurator.setSupplyCap(
                tokenConfig.tokenAddress,
                tokenConfig.caps.supplyCap
            );
            configurator.setBorrowCap(
                tokenConfig.tokenAddress,
                tokenConfig.caps.borrowCap
            );
        }

        vm.stopBroadcast();
    }

    function configureAdditionalSettings(
        IPoolConfigurator configurator,
        uint256 adminKey
    ) internal {
        vm.startBroadcast(adminKey);

        string[] memory symbols = getTokenSymbols();
        for (uint256 i = 0; i < symbols.length; i++) {
            string memory symbol = symbols[i];
            TokenConfig memory tokenConfig = getTokenConfig(symbol);

            if (tokenConfig.tokenAddress == address(0)) continue;
            if (
                pool.getReserveData(tokenConfig.tokenAddress).aTokenAddress ==
                address(0)
            ) {
                continue;
            }

            configurator.setReserveFactor(
                tokenConfig.tokenAddress,
                tokenConfig.reserveFactor
            );

            if (tokenConfig.borrowingEnabled) {
                configurator.setReserveBorrowing(
                    tokenConfig.tokenAddress,
                    true
                );
            }

            configurator.setReserveActive(tokenConfig.tokenAddress, true);
        }

        vm.stopBroadcast();
    }
}
