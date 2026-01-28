// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";

contract KaskadTokenomicsReporter {
    Vm private constant vm =
        Vm(address(bytes20(uint160(uint256(keccak256("hevm cheat code"))))));

    struct TokenomicsContracts {
        address teamMultisig;
        address treasury;
        address basket;
        address emissionVault;
        address kskd;
        address stKskdVault;
        address supplyAdjustment;
        address communityVesting;
        address strategy;
        address governor;
        address emissionManager;
        address rewardsController;
        address activityTracker;
        address growthPool;
        address daoSplitter;
    }

    struct TokenomicsParams {
        uint16 emissionSplitBps;
        uint16 cashflowToVotersBps;
        uint16 coreFundingBps;
        uint256 growthBudget;
    }

    function writeJsonReportTokenomics(
        TokenomicsContracts memory c,
        TokenomicsParams memory p
    ) external returns (string memory) {
        string memory fileName;
        if (block.chainid == 31337) {
            fileName = "local-kaskad-tokenomics.json";
        } else {
            fileName = string.concat(
                vm.toString(block.chainid),
                "-kaskad-tokenomics.json"
            );
        }

        string memory key = "tokenomics-report";

        vm.serializeAddress(key, "teamMultisig", c.teamMultisig);
        vm.serializeAddress(key, "treasury", c.treasury);
        vm.serializeAddress(key, "basket", c.basket);
        vm.serializeAddress(key, "emissionVault", c.emissionVault);
        vm.serializeAddress(key, "kskd", c.kskd);
        vm.serializeAddress(key, "stKskdVault", c.stKskdVault);
        vm.serializeAddress(key, "supplyAdjustment", c.supplyAdjustment);
        vm.serializeAddress(key, "communityVesting", c.communityVesting);
        vm.serializeAddress(key, "strategy", c.strategy);
        vm.serializeAddress(key, "governor", c.governor);
        vm.serializeAddress(key, "emissionManager", c.emissionManager);
        vm.serializeAddress(key, "rewardsController", c.rewardsController);
        vm.serializeAddress(key, "activityTracker", c.activityTracker);
        vm.serializeAddress(key, "growthPool", c.growthPool);
        string memory output = vm.serializeAddress(
            key,
            "daoSplitter",
            c.daoSplitter
        );

        output = vm.serializeUint(key, "emissionSplitBps", p.emissionSplitBps);
        output = vm.serializeUint(
            key,
            "cashflowToVotersBps",
            p.cashflowToVotersBps
        );
        output = vm.serializeUint(key, "coreFundingBps", p.coreFundingBps);
        output = vm.serializeUint(key, "growthBudget", p.growthBudget);

        string memory path = string.concat("./reports/", fileName);
        vm.createDir("./reports", true);
        vm.writeJson(output, path);
        return path;
    }
}

