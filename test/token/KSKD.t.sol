// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KSKD} from "../../src/KSKD.sol";

contract KSKDTest is Test {
    KSKD internal token;
    address internal emissionVault = address(0x1);
    address internal community = address(0x2);
    address internal team = address(0x3);
    address internal ecosystem = address(0x4);

    function setUp() public {
        token = new KSKD("Kaskad", "KSKD", emissionVault, community, team, ecosystem);
    }

    function testConstructorMintAllocation() public {
        uint256 supply = token.TOTAL_SUPPLY();
        assertEq(token.totalSupply(), supply);
        assertEq(token.balanceOf(emissionVault), (supply * 39) / 100);      // 39%
        assertEq(token.balanceOf(community), (supply * 2326) / 10000);      // 23.26%
        assertEq(token.balanceOf(team), (supply * 125) / 1000);             // 12.5%
        assertEq(token.balanceOf(ecosystem), (supply * 2524) / 10000);      // 25.24%
    }

    function testBurn() public {
        vm.prank(emissionVault);
        token.burn(1 ether);
        assertEq(token.totalSupply(), token.TOTAL_SUPPLY() - 1 ether);
        assertEq(token.balanceOf(emissionVault), (token.TOTAL_SUPPLY() * 39) / 100 - 1 ether);
    }
}

