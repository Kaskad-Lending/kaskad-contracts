// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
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
        manager.grantRole(manager.DISTRIBUTOR_ROLE(), address(this));
        manager.grantRole(manager.GROWTH_POOL_ROLE(), address(this));

        address[] memory s = new address[](1);
        s[0] = supplierAsset;
        address[] memory b = new address[](0);
        manager.configureAssets(s, b);
    }

    function _distributed() internal view returns (uint256) {
        return rc.distributedOver(supplierAsset, epochStart, epochStart + DURATION);
    }

    function test_midEpochRollover_fullDistribution_halfway() public {
        uint256 base = vault.epochEmission(0);
        uint256 rollover = base;

        vm.warp(epochStart + DURATION / 2);
        manager.updateEmissionWithRollover(0, rollover);

        uint256 distributed = _distributed();
        uint256 intended = base + rollover;
        assertApproxEqAbs(distributed, intended, DURATION, "halfway bump: distributed == intended");
    }

    function test_midEpochRollover_fullDistribution_late() public {
        uint256 base = vault.epochEmission(0);
        uint256 rollover = 200 ether;

        vm.warp(epochStart + (DURATION * 9) / 10);
        manager.updateEmissionWithRollover(0, rollover);

        uint256 distributed = _distributed();
        uint256 intended = base + rollover;
        assertApproxEqAbs(distributed, intended, DURATION, "late bump: distributed == intended");
    }

    function test_midEpochGrowthBoost_fullDistribution() public {
        uint256 base = vault.epochEmission(0);
        uint256 boost = 400 ether;

        vm.warp(epochStart + DURATION / 3);
        manager.notifyGrowthPoolReward(boost);

        uint256 distributed = _distributed();
        uint256 intended = base + boost;
        assertApproxEqAbs(distributed, intended, DURATION, "mid-epoch boost: distributed == intended");
    }

    function test_twoBumps_inSameEpoch_fullDistribution() public {
        uint256 base = vault.epochEmission(0);

        vm.warp(epochStart + DURATION / 4);
        manager.updateEmissionWithRollover(0, 100 ether);

        vm.warp(epochStart + (DURATION * 2) / 3);
        manager.notifyGrowthPoolReward(250 ether);

        uint256 distributed = _distributed();
        uint256 intended = base + 100 ether + 250 ether;
        assertApproxEqAbs(distributed, intended, DURATION * 2, "two bumps: distributed == intended");
    }

    function test_baseOnly_distributesFullBase() public {
        uint256 base = vault.epochEmission(0);
        uint256 distributed = _distributed();
        assertApproxEqAbs(distributed, base, DURATION, "base: distributed == base");
    }

    function test_postEpochBump_doesNothingForPastEpoch() public {
        uint256 base = vault.epochEmission(0);

        vm.warp(epochStart + DURATION + 1);

        uint256 distBefore = _distributed();
        manager.updateEmissionWithRollover(0, 500 ether);
        uint256 distAfter = _distributed();

        assertApproxEqAbs(distAfter, distBefore, DURATION, "no new distribution after epoch end");
        assertApproxEqAbs(distAfter, base, DURATION, "epoch 0 still distributes exactly base");
    }

    function test_pastEpochUpdate_doesNotClobberCurrentRate() public {
        vm.warp(epochStart + DURATION + 1);
        uint88 rateInEpoch1Before = rc.lastRate(supplierAsset);
        assertGt(rateInEpoch1Before, 0, "precondition: rate is nonzero");

        manager.updateEmissionWithRollover(0, 500 ether);

        uint88 rateInEpoch1After = rc.lastRate(supplierAsset);
        assertEq(rateInEpoch1After, rateInEpoch1Before, "past-epoch update must not change current rate");

        vm.warp(epochStart + 2 * DURATION);
        uint256 epoch1Dist = rc.distributedOver(supplierAsset, epochStart + DURATION, epochStart + 2 * DURATION);
        assertApproxEqAbs(epoch1Dist, vault.epochEmission(0), DURATION, "epoch 1 emissions preserved");
    }

    function test_futureEpochUpdate_doesNotClobberCurrentRate() public {
        uint88 rateBefore = rc.lastRate(supplierAsset);
        assertGt(rateBefore, 0);

        manager.updateEmissionWithRollover(5, 500 ether);

        uint88 rateAfter = rc.lastRate(supplierAsset);
        assertEq(rateAfter, rateBefore, "future-epoch update must not change current rate");
    }

    function test_futureEpochMisCall_doesNotPhantomAccrue() public {
        manager.updateEmissionWithRollover(5, 1_000 ether);

        vm.warp(epochStart + 5 * DURATION);
        manager.updateEmissionWithRollover(5, 1_000 ether);

        vm.warp(epochStart + 6 * DURATION);
        uint256 distEpoch5 = rc.distributedOver(supplierAsset, epochStart + 5 * DURATION, epochStart + 6 * DURATION);
        uint256 expected = vault.epochEmission(5) + 1_000 ether;
        assertApproxEqAbs(distEpoch5, expected, DURATION, "no phantom accrual: full budget distributed in epoch 5");
    }
}
