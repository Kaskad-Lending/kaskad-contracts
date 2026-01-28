// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {DeployKaskadTokenomics} from "./DeployKaskadTokenomics.s.sol";
import {KSKD} from "../src/KSKD.sol";
import {MockKSKD} from "../src/mocks/MockKSKD.sol";

/// @title LocalDeployKaskadTokenomics
/// @notice Local deployment with MockKSKD for mintable liquidity
contract LocalDeployKaskadTokenomics is DeployKaskadTokenomics {
    
    /// @notice Override to use MockKSKD which has public mint()
    function _createKSKD(
        Contracts memory c,
        DeployConfig memory,
        address teamVestingAddr
    ) internal override returns (KSKD) {
        return new MockKSKD(
            "Kaskad", "KSKD",
            address(c.emissionVault), c.teamMultisig,
            teamVestingAddr, c.treasury
        );
    }
}

