// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {KSKD} from "../../src/KSKD.sol";

contract MockKSKD is KSKD {
    constructor(address kaskadMultisig) KSKD(kaskadMultisig) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
