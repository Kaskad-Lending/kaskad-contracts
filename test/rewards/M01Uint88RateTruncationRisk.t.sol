// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

contract MockStrategyM01 {
    uint16 public emissionSplitBps = 10_000;

    function setEmissionSplitBps(uint16 bps) external {
        emissionSplitBps = bps;
    }
}

contract MockRewardsControllerM01 {
    mapping(address => uint256) public emissionPerSecond;

    function configureAssets(RewardsDataTypes.RewardsConfigInput[] memory config) external {
        for (uint256 i; i < config.length; ++i) {
            emissionPerSecond[config[i].asset] = config[i].emissionPerSecond;
        }
    }

    function setEmissionPerSecond(address asset, address[] calldata, uint88[] calldata rates) external {
        emissionPerSecond[asset] = rates[0];
    }
}

contract M01Uint88RateTruncationRiskTest is Test {
    uint256 internal constant DURATION = 30 days;
    uint256 internal constant EMISSION_POOL = 390_000_000 ether;
    uint256 internal constant MAX_ROLLOVER_BPS = 6500;

    EmissionManager internal manager;
    KSKDEmissionVault internal vault;
    ERC20Mintable internal kskd;
    MockStrategyM01 internal strategy;
    MockRewardsControllerM01 internal rewards;

    address internal supplierAsset = address(0xA1);
    uint256 internal epochStart;

    function setUp() public {
        epochStart = block.timestamp;
        vault = new KSKDEmissionVault(epochStart, DURATION);
        kskd = new ERC20Mintable("KSKD", "K", 18);
        kskd.mint(address(vault), EMISSION_POOL);
        strategy = new MockStrategyM01();
        rewards = new MockRewardsControllerM01();

        manager = new EmissionManager(address(this), vault, address(strategy), address(kskd), epochStart, DURATION);
        manager.initialize(address(rewards));
        vault.initialize(kskd, address(manager));
    }

    function _updateEmissionWithRollover(uint256 epoch, uint256 rolloverAmount) internal {
        vm.prank(address(rewards));
        manager.updateEmissionWithRollover(epoch, rolloverAmount);
    }

    function _configureSingleSupplierAtLastSecond(uint256 epoch) internal {
        vm.warp(vault.end(epoch) - 1);

        address[] memory supplierAssets = new address[](1);
        supplierAssets[0] = supplierAsset;
        address[] memory borrowerAssets = new address[](0);
        manager.configureAssets(supplierAssets, borrowerAssets);
    }

    function test_protocolBoundedWorstCaseRolloverDoesNotOverflowUint88() public {
        uint256 targetEpoch = 20;
        _configureSingleSupplierAtLastSecond(targetEpoch);

        uint256 maxRollover = (vault.emissionPool() * MAX_ROLLOVER_BPS) / 10_000;
        uint256 intendedRate = vault.epochEmission(targetEpoch) + maxRollover;

        assertLt(intendedRate, uint256(type(uint88).max));

        _updateEmissionWithRollover(targetEpoch, maxRollover);

        assertEq(rewards.emissionPerSecond(supplierAsset), intendedRate);
    }

    function test_protocolSchedulePeakRolloverBudgetStaysBelowUint88Max() public view {
        uint256 emittedBefore;
        uint256 peakBudget;
        uint256 peakEpoch;

        for (uint256 epoch; epoch <= 35; ++epoch) {
            uint256 maxRollover = (emittedBefore * MAX_ROLLOVER_BPS) / 10_000;
            uint256 budget = vault.epochEmission(epoch) + maxRollover;
            if (budget > peakBudget) {
                peakBudget = budget;
                peakEpoch = epoch;
            }
            emittedBefore += vault.epochEmission(epoch);
        }

        assertEq(peakEpoch, 34);
        assertEq(peakBudget, 259_058_823_529_411_764_705_882_347);
        assertLt(peakBudget, uint256(type(uint88).max));
    }

    function test_unboundedDistributorRolloverRevertsInsteadOfTruncating() public {
        uint256 targetEpoch = 20;
        _configureSingleSupplierAtLastSecond(targetEpoch);

        uint256 overflowRollover = uint256(type(uint88).max) + 1 - vault.epochEmission(targetEpoch);
        uint256 intendedRate = vault.epochEmission(targetEpoch) + overflowRollover;

        assertEq(intendedRate, uint256(type(uint88).max) + 1);

        uint256 rateBefore = rewards.emissionPerSecond(supplierAsset);
        vm.prank(address(rewards));
        vm.expectRevert(abi.encodeWithSelector(SafeCast.SafeCastOverflowedUintDowncast.selector, 88, intendedRate));
        manager.updateEmissionWithRollover(targetEpoch, overflowRollover);

        assertEq(rewards.emissionPerSecond(supplierAsset), rateBefore);
    }
}
