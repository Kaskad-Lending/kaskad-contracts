// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;
import "src/MarketInput.sol";
import {Environment} from "./utils/Environment.sol";

contract KaskadMarketInput is MarketInput, Environment {
    bytes32 public constant SALT = bytes32("Kaskad-lending");

    function run() public virtual {}

    function _getMarketInput(
        address deployer
    )
        internal
        virtual
        override
        returns (
            Roles memory roles,
            MarketConfig memory config,
            DeployFlags memory flags,
            MarketReport memory deployedContracts
        )
    {
        roles.marketOwner = deployer;
        roles.emergencyAdmin = deployer;
        roles.poolAdmin = deployer;

        config.networkBaseTokenPriceInUsdProxyAggregator = getTokenConfig(
            env.baseTokenAggregator
        ).priceFeed;

        config
            .marketReferenceCurrencyPriceInUsdProxyAggregator = getTokenConfig(
            env.referenceCurrencyAggregator
        ).priceFeed;

        config.marketId = "Kaskad Lending";
        config.oracleDecimals = 8;

        config.paraswapAugustusRegistry = address(0); // Some of functions with paraswap will not work
        config.l2SequencerUptimeFeed = address(0); // Oracle sequence address needed for L2 deployment
        config.l2PriceOracleSentinelGracePeriod = 0; // Set if sequence will be deployed

        config.providerId = 1337;
        config.salt = SALT;
        config.wrappedNativeToken = getBaseTokenAddress();

        config.incentivesProxy = address(0); //Will create automatically if contract is not provided check AaveV3PeripheryBatch.sol
        config.treasury = address(0); // Will create automatically if contract is not provided check AaveV3PeripheryBatch.sol
        config.treasuryPartner = address(0);
        config.treasurySplitPercent = 0;

        flags.l2 = false;

        return (roles, config, flags, deployedContracts);
    }
}
