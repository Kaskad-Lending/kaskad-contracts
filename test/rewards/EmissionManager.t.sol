// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
import {IEmissionManager} from "../../src/interfaces/IEmissionManager.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";

/// @dev Mock strategy that returns configurable emissionSplitBps
contract MockStrategyForEmission {
    uint16 public emissionSplitBps = 5000;
    
    function setEmissionSplitBps(uint16 bps) external {
        emissionSplitBps = bps;
    }
}

contract EmissionManagerTest is Test {
    EmissionManager internal manager;
    KSKDEmissionVault internal vault;
    ERC20Mintable internal kskd;
    MockStrategyForEmission internal strategy;
    address internal governor = address(this);
    address internal rewardsController = address(0x9);

    function setUp() public {
        vault = new KSKDEmissionVault();
        kskd = new ERC20Mintable("KSKD", "K", 18);
        kskd.mint(address(vault), 1_000_000 ether);
        strategy = new MockStrategyForEmission();
        manager = new EmissionManager(
            governor,
            vault,
            address(strategy),
            address(kskd)
        );
        manager.initialize(rewardsController);
        // Initialize vault with manager as emission manager
        vault.initialize(kskd, address(manager));
    }

    function testEmissionSplitFromStrategy() public {
        assertEq(manager.emissionSplitBps(), 5000);
        strategy.setEmissionSplitBps(6000);
        assertEq(manager.emissionSplitBps(), 6000);
    }

    function testDistributeEpochEmission() public {
        manager.distributeEpochEmission(0);
        assertTrue(vault.epochClaimed(0));
        assertGt(vault.emittedTotal(), 0);
    }

    function testDistributeEpochTwiceReverts() public {
        manager.distributeEpochEmission(0);
        vm.expectRevert(KSKDEmissionVault.EpochAlreadyClaimed.selector);
        manager.distributeEpochEmission(0);
    }
}

