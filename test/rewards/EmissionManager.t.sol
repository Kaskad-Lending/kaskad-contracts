// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
import {IEmissionManager} from "../../src/interfaces/IEmissionManager.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";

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
    MockRewardsControllerForEmission internal rewardsControllerMock;
    address internal governor = address(this);
    address internal supplierAsset = address(0xA1);
    address internal borrowerAsset = address(0xB1);

    function setUp() public {
        vault = new KSKDEmissionVault(block.timestamp, 30 days);
        kskd = new ERC20Mintable("KSKD", "K", 18);
        kskd.mint(address(vault), 1_000_000 ether);
        strategy = new MockStrategyForEmission();
        rewardsControllerMock = new MockRewardsControllerForEmission();
        manager = new EmissionManager(governor, vault, address(strategy), address(kskd), block.timestamp, 30 days);
        manager.initialize(address(rewardsControllerMock));
        // Initialize vault with manager as emission manager
        vault.initialize(kskd, address(manager));
        // FIX C-18: Grant DISTRIBUTOR_ROLE to test contract
        manager.grantRole(manager.DISTRIBUTOR_ROLE(), address(this));
        manager.grantRole(manager.GROWTH_POOL_ROLE(), address(this));
    }

    function testEmissionSplitFromStrategy() public {
        assertEq(manager.emissionSplitBps(), 5000);
        strategy.setEmissionSplitBps(6000);
        assertEq(manager.emissionSplitBps(), 6000);
    }

    function testDistributeEpochEmission() public {
        // FIX C-18: Use maybeDistributeEpoch (distributeEpochEmission is now internal)
        manager.maybeDistributeEpoch(0);
        assertTrue(vault.epochClaimed(0));
        assertGt(vault.emittedTotal(), 0);
    }

    function testDistributeEpochTwiceReverts() public {
        manager.maybeDistributeEpoch(0);
        // Second call returns false (already claimed), doesn't revert
        bool distributed = manager.maybeDistributeEpoch(0);
        assertFalse(distributed);
    }

    function testUnauthorizedDistributorReverts() public {
        address attacker = address(0xBAD);
        vm.prank(attacker);
        vm.expectRevert();
        manager.maybeDistributeEpoch(0);
    }

    function testNotifyGrowthPoolRewardUpdatesConfiguredAssets() public {
        strategy.setEmissionSplitBps(10000);

        address[] memory supplierAssets = new address[](1);
        supplierAssets[0] = supplierAsset;
        address[] memory borrowerAssets = new address[](0);
        manager.configureAssets(supplierAssets, borrowerAssets);

        uint256 growthBoost = 120 ether;
        manager.notifyGrowthPoolReward(growthBoost);

        uint256 expectedRate = (vault.epochEmission(0) + growthBoost) / 30 days;
        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), expectedRate);

        manager.updateEmissionWithRollover(0, 0);
        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), expectedRate);
    }

    function testConfigureAssetsIncludesStoredBoostAndRollover() public {
        strategy.setEmissionSplitBps(6000);

        uint256 growthBoost = 200 ether;
        uint256 rollover = 300 ether;
        manager.notifyGrowthPoolReward(growthBoost);
        manager.updateEmissionWithRollover(0, rollover);

        address[] memory supplierAssets = new address[](1);
        supplierAssets[0] = supplierAsset;
        address[] memory borrowerAssets = new address[](1);
        borrowerAssets[0] = borrowerAsset;
        manager.configureAssets(supplierAssets, borrowerAssets);

        uint256 totalEmission = vault.epochEmission(0) + growthBoost + rollover;
        uint256 expectedSupplierRate = ((totalEmission * 6000) / 10000) / 30 days;
        uint256 expectedBorrowerRate = (totalEmission - ((totalEmission * 6000) / 10000)) / 30 days;

        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), expectedSupplierRate);
        assertEq(rewardsControllerMock.emissionPerSecond(borrowerAsset), expectedBorrowerRate);
    }
}

contract MockRewardsControllerForEmission {
    mapping(address => uint256) internal _emissionPerSecond;

    function configureAssets(RewardsDataTypes.RewardsConfigInput[] memory config) external {
        for (uint256 i = 0; i < config.length; ++i) {
            _emissionPerSecond[config[i].asset] = config[i].emissionPerSecond;
        }
    }

    function setEmissionPerSecond(address asset, address[] calldata, uint88[] calldata newEmissionsPerSecond) external {
        _emissionPerSecond[asset] = newEmissionsPerSecond[0];
    }

    function emissionPerSecond(address asset) external view returns (uint256) {
        return _emissionPerSecond[asset];
    }
}
