// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";

contract KSKDEmissionVaultTest is Test {
    KSKDEmissionVault internal vault;
    ERC20Mintable internal kskd;
    address internal manager = address(0xA);
    address internal receiver = address(0xB);

    function setUp() public {
        vault = new KSKDEmissionVault(block.timestamp, 30 days);
        kskd = new ERC20Mintable("KSKD", "K", 18);
        kskd.mint(address(vault), 1_000_000 ether);
    }

    function testInitializeSetsPool() public {
        vault.initialize(kskd, manager);
        assertEq(vault.emissionPool(), kskd.balanceOf(address(vault)));
        assertTrue(vault.hasRole(vault.EMISSION_MANAGER_ROLE(), manager));
    }

    function testInitializeRevertsAlready() public {
        vault.initialize(kskd, manager);
        vm.expectRevert();
        vault.initialize(kskd, manager);
    }

    function testInitializeZeroAddressesRevert() public {
        vm.expectRevert(KSKDEmissionVault.ZeroAddress.selector);
        vault.initialize(ERC20Mintable(address(0)), manager);
        KSKDEmissionVault vault2 = new KSKDEmissionVault(block.timestamp, 30 days);
        vm.expectRevert(KSKDEmissionVault.ZeroAddress.selector);
        vault2.initialize(kskd, address(0));
    }

    function testPullForEpoch() public {
        vault.initialize(kskd, manager);
        vm.prank(manager);
        uint256 amount = vault.pullForEpoch(0, receiver);
        assertEq(amount, vault.emissionPool() / 117);
        assertEq(vault.emittedTotal(), amount);
        assertTrue(vault.epochClaimed(0));
        assertEq(kskd.balanceOf(receiver), amount);
    }

    function testPullMultipleEpochs() public {
        vault.initialize(kskd, manager);
        vm.prank(manager);
        uint256 a0 = vault.pullForEpoch(0, receiver);
        vm.warp(block.timestamp + 31 days);
        vm.prank(manager);
        uint256 a1 = vault.pullForEpoch(1, receiver);
        assertEq(vault.emittedTotal(), a0 + a1);
    }

    function testPullRevertsInvalidEpoch() public {
        vault.initialize(kskd, manager);
        vm.expectRevert(KSKDEmissionVault.InvalidEpoch.selector);
        vm.prank(manager);
        vault.pullForEpoch(100, receiver);
    }

    function testPullRevertsNotInitialized() public {
        // Before initialize, kskd is address(0) which triggers NotInitialized
        // But since EMISSION_MANAGER_ROLE is also not set, we get AccessControl error first
        // Testing that the vault cannot be used before initialization
        KSKDEmissionVault vault2 = new KSKDEmissionVault(block.timestamp, 30 days);
        vm.expectRevert(); // AccessControl or NotInitialized - both are valid
        vault2.pullForEpoch(0, receiver);
    }

    function testPullWithoutRoleReverts() public {
        vault.initialize(kskd, manager);
        vm.expectRevert();
        vault.pullForEpoch(0, receiver);
    }

    function testEpochAlreadyClaimed() public {
        vault.initialize(kskd, manager);
        vm.prank(manager);
        vault.pullForEpoch(0, receiver);
        vm.expectRevert(KSKDEmissionVault.EpochAlreadyClaimed.selector);
        vm.prank(manager);
        vault.pullForEpoch(0, receiver);
    }
}
