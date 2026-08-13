// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {IEmissionManager} from "../../src/interfaces/IEmissionManager.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";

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

        vault.initialize(kskd, address(manager));
    }

    function testEmissionSplitFromStrategy() public {
        assertEq(manager.emissionSplitBps(), 5000);
        strategy.setEmissionSplitBps(6000);
        assertEq(manager.emissionSplitBps(), 6000);
    }

    function testDistributeEpochEmission() public {
        vm.prank(address(rewardsControllerMock));
        manager.maybeDistributeEpoch(0);
        assertTrue(vault.epochClaimed(0));
        assertGt(vault.emittedTotal(), 0);
    }

    function testDistributeEpochTwiceReverts() public {
        vm.prank(address(rewardsControllerMock));
        manager.maybeDistributeEpoch(0);

        vm.prank(address(rewardsControllerMock));
        bool distributed = manager.maybeDistributeEpoch(0);
        assertFalse(distributed);
    }

    function testUnauthorizedDistributorReverts() public {
        address attacker = address(0xBAD);
        vm.prank(attacker);
        vm.expectRevert();
        manager.maybeDistributeEpoch(0);
    }

    function testUpdateEmissionWithRolloverUpdatesConfiguredAssets() public {
        strategy.setEmissionSplitBps(10000);

        address[] memory supplierAssets = new address[](1);
        supplierAssets[0] = supplierAsset;
        address[] memory borrowerAssets = new address[](0);
        manager.configureAssets(supplierAssets, borrowerAssets);

        uint256 rollover = 120 ether;
        vm.prank(address(rewardsControllerMock));
        manager.updateEmissionWithRollover(0, rollover);

        uint256 expectedRate = (vault.epochEmission(0) + rollover) / 30 days;
        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), expectedRate);

        vm.prank(address(rewardsControllerMock));
        manager.updateEmissionWithRollover(0, 0);
        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), expectedRate);
    }

    function testConfigureAssetsIncludesStoredRollover() public {
        strategy.setEmissionSplitBps(6000);

        uint256 rollover = 300 ether;
        vm.prank(address(rewardsControllerMock));
        manager.updateEmissionWithRollover(0, rollover);

        address[] memory supplierAssets = new address[](1);
        supplierAssets[0] = supplierAsset;
        address[] memory borrowerAssets = new address[](1);
        borrowerAssets[0] = borrowerAsset;
        manager.configureAssets(supplierAssets, borrowerAssets);

        uint256 totalEmission = vault.epochEmission(0) + rollover;
        uint256 expectedSupplierRate = ((totalEmission * 6000) / 10000) / 30 days;
        uint256 expectedBorrowerRate = (totalEmission - ((totalEmission * 6000) / 10000)) / 30 days;

        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), expectedSupplierRate);
        assertEq(rewardsControllerMock.emissionPerSecond(borrowerAsset), expectedBorrowerRate);
    }

    function testConfigureAssetsZeroesRemovedAssets() public {
        strategy.setEmissionSplitBps(10000);

        address[] memory firstSupplierAssets = new address[](1);
        firstSupplierAssets[0] = supplierAsset;
        manager.configureAssets(firstSupplierAssets, new address[](0));

        uint256 expectedRate = vault.epochEmission(0) / 30 days;
        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), expectedRate);

        address replacementAsset = address(0xA2);
        address[] memory secondSupplierAssets = new address[](1);
        secondSupplierAssets[0] = replacementAsset;
        manager.configureAssets(secondSupplierAssets, new address[](0));

        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), 0);
        assertEq(rewardsControllerMock.emissionPerSecond(replacementAsset), expectedRate);
    }

    function testConfigureAssetsRejectsZeroAndDuplicateAssets() public {
        address[] memory supplierAssets = new address[](2);
        supplierAssets[0] = supplierAsset;
        supplierAssets[1] = supplierAsset;

        vm.expectRevert(abi.encodeWithSelector(EmissionManager.DuplicateAsset.selector, supplierAsset));
        manager.configureAssets(supplierAssets, new address[](0));

        address[] memory zeroBorrowerAssets = new address[](1);
        zeroBorrowerAssets[0] = address(0);

        vm.expectRevert(IEmissionManager.ZeroAddress.selector);
        manager.configureAssets(new address[](0), zeroBorrowerAssets);
    }

    function testInvalidSplitRevertsBeforeRateOrDistributionMutation() public {
        strategy.setEmissionSplitBps(10001);

        address[] memory supplierAssets = new address[](1);
        supplierAssets[0] = supplierAsset;

        vm.expectRevert(IEmissionManager.InvalidSplit.selector);
        manager.configureAssets(supplierAssets, new address[](0));
        assertEq(rewardsControllerMock.emissionPerSecond(supplierAsset), 0);

        vm.prank(address(rewardsControllerMock));
        vm.expectRevert(IEmissionManager.InvalidSplit.selector);
        manager.maybeDistributeEpoch(0);
        assertFalse(vault.epochClaimed(0));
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
