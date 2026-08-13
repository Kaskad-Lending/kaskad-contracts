// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";

contract MockStrategyMid {
    uint16 public emissionSplitBps = 10_000;

    function setEmissionSplitBps(uint16 bps) external {
        emissionSplitBps = bps;
    }
}

contract MockRCMid {
    struct RateChange {
        uint256 ts;
        uint88 rate;
    }
    mapping(address => RateChange[]) public history;

    function configureAssets(RewardsDataTypes.RewardsConfigInput[] memory config) external {
        for (uint256 i = 0; i < config.length; ++i) {
            history[config[i].asset].push(RateChange({ts: block.timestamp, rate: config[i].emissionPerSecond}));
        }
    }

    function setEmissionPerSecond(address asset, address[] calldata, uint88[] calldata rates) external {
        history[asset].push(RateChange({ts: block.timestamp, rate: rates[0]}));
    }

    function distributedOver(address asset, uint256 epochStart, uint256 epochEnd)
        external
        view
        returns (uint256 total)
    {
        RateChange[] storage h = history[asset];
        uint256 n = h.length;
        if (n == 0) return 0;
        for (uint256 i = 0; i < n; ++i) {
            uint256 from = h[i].ts < epochStart ? epochStart : h[i].ts;
            uint256 to = i + 1 < n ? h[i + 1].ts : epochEnd;
            if (to > epochEnd) to = epochEnd;
            if (to <= from) continue;
            total += uint256(h[i].rate) * (to - from);
        }
    }

    function lastRate(address asset) external view returns (uint88) {
        RateChange[] storage h = history[asset];
        return h.length == 0 ? 0 : h[h.length - 1].rate;
    }
}

contract EmissionRateMidEpochTest is Test {
    uint256 internal constant DURATION = 30 days;

    EmissionManager internal manager;
    KSKDEmissionVault internal vault;
    ERC20Mintable internal kskd;
    MockStrategyMid internal strategy;
    MockRCMid internal rc;

    address internal supplierAsset = address(0xA1);
    uint256 internal epochStart;

    function setUp() public {
        epochStart = block.timestamp;

        vault = new KSKDEmissionVault(epochStart, DURATION);
        kskd = new ERC20Mintable("KSKD", "K", 18);
        kskd.mint(address(vault), 1_000_000_000 ether);
        strategy = new MockStrategyMid();
        rc = new MockRCMid();
        manager = new EmissionManager(address(this), vault, address(strategy), address(kskd), epochStart, DURATION);
        manager.initialize(address(rc));
        vault.initialize(kskd, address(manager));

        address[] memory s = new address[](1);
        s[0] = supplierAsset;
        address[] memory b = new address[](0);
        manager.configureAssets(s, b);
    }

    function _distributed() internal view returns (uint256) {
        return rc.distributedOver(supplierAsset, epochStart, epochStart + DURATION);
    }

    function _updateEmissionWithRollover(uint256 epoch, uint256 rolloverAmount) internal {
        vm.prank(address(rc));
        manager.updateEmissionWithRollover(epoch, rolloverAmount);
    }

    function test_midEpochRollover_fullDistribution_halfway() public {
        uint256 base = vault.epochEmission(0);
        uint256 rollover = base;

        vm.warp(epochStart + DURATION / 2);
        _updateEmissionWithRollover(0, rollover);

        uint256 distributed = _distributed();
        uint256 intended = base + rollover;
        assertApproxEqAbs(distributed, intended, DURATION, "halfway bump: distributed == intended");
    }

    function test_midEpochRollover_fullDistribution_late() public {
        uint256 base = vault.epochEmission(0);
        uint256 rollover = 200 ether;

        vm.warp(epochStart + (DURATION * 9) / 10);
        _updateEmissionWithRollover(0, rollover);

        uint256 distributed = _distributed();
        uint256 intended = base + rollover;
        assertApproxEqAbs(distributed, intended, DURATION, "late bump: distributed == intended");
    }

    function test_twoBumps_inSameEpoch_fullDistribution() public {
        uint256 base = vault.epochEmission(0);

        vm.warp(epochStart + DURATION / 4);
        _updateEmissionWithRollover(0, 100 ether);

        vm.warp(epochStart + (DURATION * 2) / 3);
        _updateEmissionWithRollover(0, 350 ether);

        uint256 distributed = _distributed();
        uint256 intended = base + 350 ether;
        assertApproxEqAbs(distributed, intended, DURATION * 2, "two bumps: distributed == intended");
    }

    function test_baseOnly_distributesFullBase() public {
        uint256 base = vault.epochEmission(0);
        uint256 distributed = _distributed();
        assertApproxEqAbs(distributed, base, DURATION, "base: distributed == base (no bump)");
    }

    function test_postEpochBump_doesNothingForPastEpoch() public {
        uint256 base = vault.epochEmission(0);

        vm.warp(epochStart + DURATION + 1);

        uint256 distBefore = _distributed();
        _updateEmissionWithRollover(0, 500 ether);
        uint256 distAfter = _distributed();

        assertApproxEqAbs(distAfter, distBefore, DURATION, "no new distribution after epoch end");
        assertApproxEqAbs(distAfter, base, DURATION, "epoch 0 still distributes exactly base");
    }

    function test_pastEpochUpdate_doesNotClobberCurrentRate() public {
        vm.warp(epochStart + DURATION + 1);
        uint88 rateInEpoch1Before = rc.lastRate(supplierAsset);
        assertGt(rateInEpoch1Before, 0, "precondition: rate is nonzero");

        _updateEmissionWithRollover(0, 500 ether);

        uint88 rateInEpoch1After = rc.lastRate(supplierAsset);
        assertEq(rateInEpoch1After, rateInEpoch1Before, "SA1: past-epoch update must not change current rate");

        vm.warp(epochStart + 2 * DURATION);
        uint256 epoch1Dist = rc.distributedOver(supplierAsset, epochStart + DURATION, epochStart + 2 * DURATION);

        assertApproxEqAbs(epoch1Dist, vault.epochEmission(0), DURATION, "SA1: epoch 1 emissions preserved");
    }

    function test_futureEpochUpdate_doesNotClobberCurrentRate() public {
        uint88 rateBefore = rc.lastRate(supplierAsset);
        assertGt(rateBefore, 0);

        _updateEmissionWithRollover(5, 500 ether);

        uint88 rateAfter = rc.lastRate(supplierAsset);
        assertEq(rateAfter, rateBefore, "SA1: future-epoch update must not change current rate");
    }

    function test_futureEpochMisCall_doesNotPhantomAccrue() public {
        _updateEmissionWithRollover(5, 1_000 ether);

        vm.warp(epochStart + 5 * DURATION);
        _updateEmissionWithRollover(5, 1_000 ether);

        vm.warp(epochStart + 6 * DURATION);
        uint256 distEpoch5 = rc.distributedOver(supplierAsset, epochStart + 5 * DURATION, epochStart + 6 * DURATION);
        uint256 expected = vault.epochEmission(5) + 1_000 ether;
        assertApproxEqAbs(distEpoch5, expected, DURATION, "no phantom accrual: full budget distributed in epoch 5");
    }
}
