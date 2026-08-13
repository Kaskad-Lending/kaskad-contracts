// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EmissionManagerV2} from "../../src/dao/EmissionManagerV2.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";

contract MockToken {
    uint256 public totalSupply;
    address public UNDERLYING_ASSET_ADDRESS;

    constructor(address underlying_) {
        UNDERLYING_ASSET_ADDRESS = underlying_;
    }

    function setTotalSupply(uint256 s) external {
        totalSupply = s;
    }
}

contract MockUnderlying {
    uint8 public decimals;

    constructor(uint8 d) {
        decimals = d;
    }
}

contract MockOracle {
    mapping(address => uint256) public price;

    function setPrice(address a, uint256 p) external {
        price[a] = p;
    }

    function getAssetPrice(address a) external view returns (uint256) {
        return price[a];
    }
}

contract MockStrategy {
    uint16 public emissionSplitBps = 5000;

    function setSplit(uint16 s) external {
        emissionSplitBps = s;
    }
}

contract MockVault {
    mapping(uint256 => uint256) public epochEmission;
    mapping(uint256 => bool) public epochClaimed;

    function setEmission(uint256 e, uint256 amt) external {
        epochEmission[e] = amt;
    }

    function pullForEpoch(uint256 e, address) external returns (uint256) {
        epochClaimed[e] = true;
        return epochEmission[e];
    }
}

contract MockRC {
    mapping(address => uint88) public rateOf;
    address[] public configured;

    struct ConfigInput {
        uint88 emissionPerSecond;
        uint256 totalSupply;
        uint32 distributionEnd;
        address asset;
        address reward;
        address transferStrategy;
        address rewardOracle;
    }

    function configureAssets(ConfigInput[] calldata configs) external {
        for (uint256 i = 0; i < configs.length; i++) {
            rateOf[configs[i].asset] = configs[i].emissionPerSecond;
            configured.push(configs[i].asset);
        }
    }

    function setEmissionPerSecond(address asset, address[] calldata, uint88[] calldata rates) external {
        rateOf[asset] = rates[0];
    }
}

contract EmissionManagerV2Test is Test {
    uint256 constant EPOCH_START = 1_779_710_400;
    uint256 constant DURATION = 2_592_000;
    uint256 constant BUDGET = 6_661_922e18;

    EmissionManagerV2 em;
    MockRC rc;
    MockOracle oracle;
    MockStrategy strategy;
    MockVault vault;

    MockToken aBig;
    MockToken aSmall;
    MockToken vBig;
    MockToken vDust;

    address[] sup;
    address[] bor;

    function setUp() public {
        vm.warp(EPOCH_START + DURATION + 1);

        rc = new MockRC();
        oracle = new MockOracle();
        strategy = new MockStrategy();
        vault = new MockVault();

        MockUnderlying uBig = new MockUnderlying(6);
        MockUnderlying uSmall = new MockUnderlying(8);
        aBig = new MockToken(address(uBig));
        aSmall = new MockToken(address(uSmall));
        vBig = new MockToken(address(uBig));
        vDust = new MockToken(address(uSmall));

        oracle.setPrice(address(uBig), 1e8);
        oracle.setPrice(address(uSmall), 100e8);

        aBig.setTotalSupply(1_000_000e6);
        aSmall.setTotalSupply(100e8);
        vBig.setTotalSupply(300_000e6);
        vDust.setTotalSupply(1.1e8);

        em = new EmissionManagerV2(
            address(this),
            KSKDEmissionVault(address(vault)),
            address(strategy),
            address(0xC0FFEE),
            address(oracle),
            EPOCH_START,
            DURATION
        );
        em.initialize(address(rc));

        sup = [address(aBig), address(aSmall)];
        bor = [address(vBig), address(vDust)];
        vault.setEmission(1, BUDGET);
    }

    function _remaining() internal view returns (uint256) {
        return EPOCH_START + 2 * DURATION - block.timestamp;
    }

    function test_weights_match_tvl_shares() public {
        em.configureAssets(sup, bor);

        uint256 half = BUDGET / 2;
        uint256 rt = _remaining();

        assertEq(rc.rateOf(address(aBig)), uint88(half * 1_000_000 / 1_010_000 / rt), "aBig rate");
        assertEq(rc.rateOf(address(aSmall)), uint88(half * 10_000 / 1_010_000 / rt), "aSmall rate");

        assertEq(rc.rateOf(address(vBig)), uint88(half * 300_000e8 / 300_110e8 / rt), "vBig rate");
        assertEq(rc.rateOf(address(vDust)), uint88(half * 110e8 / 300_110e8 / rt), "vDust rate");
    }

    function test_jackpot_pool_gets_dust_share() public {
        em.configureAssets(sup, bor);

        uint256 dustTotal = uint256(rc.rateOf(address(vDust))) * _remaining();
        uint256 flatTotal = BUDGET / 2 / 2;
        assertLt(dustTotal, flatTotal / 1000, "jackpot killed by >1000x");
        assertApproxEqRel(dustTotal, BUDGET / 2 * 110 / 300_110, 0.01e18, "dust share ~ tvl share");
    }

    function test_budget_conservation() public {
        em.configureAssets(sup, bor);
        uint256 rt = _remaining();
        uint256 emitted =
            (uint256(rc.rateOf(address(aBig)))
                    + rc.rateOf(address(aSmall))
                    + rc.rateOf(address(vBig))
                    + rc.rateOf(address(vDust))) * rt;
        assertLe(emitted, BUDGET, "never over budget");

        assertGt(emitted, BUDGET - 4 * rt - 2, "no material underemission");
    }

    function test_midEpoch_reweight_conserves_budget() public {
        em.configureAssets(sup, bor);
        uint256 r1 = uint256(rc.rateOf(address(aBig))) + rc.rateOf(address(aSmall)) + rc.rateOf(address(vBig))
            + rc.rateOf(address(vDust));

        uint256 dt = 10 days;
        vm.warp(block.timestamp + dt);

        aSmall.setTotalSupply(1000e8);
        em.refreshWeights();

        uint256 r2 = uint256(rc.rateOf(address(aBig))) + rc.rateOf(address(aSmall)) + rc.rateOf(address(vBig))
            + rc.rateOf(address(vDust));
        uint256 emitted = r1 * dt + r2 * _remaining();
        assertLe(emitted, BUDGET);
        assertApproxEqRel(emitted, BUDGET, 0.0001e18, "conserved through reweight");

        uint256 halfRemaining = (BUDGET - r1 * dt) / 2;
        assertApproxEqRel(
            uint256(rc.rateOf(address(aSmall))) * _remaining(),
            halfRemaining * 100_000 / 1_100_000,
            0.01e18,
            "new weight follows TVL"
        );
    }

    function test_refresh_cooldown() public {
        em.configureAssets(sup, bor);
        em.refreshWeights();
        vm.expectRevert(
            abi.encodeWithSelector(EmissionManagerV2.RefreshOnCooldown.selector, uint64(block.timestamp + 1 days))
        );
        em.refreshWeights();

        vm.warp(block.timestamp + 1 days);
        em.refreshWeights();
    }

    function test_zero_tvl_side_uniform_fallback() public {
        vBig.setTotalSupply(0);
        vDust.setTotalSupply(0);
        em.configureAssets(sup, bor);
        assertEq(rc.rateOf(address(vBig)), rc.rateOf(address(vDust)), "uniform when side TVL=0");
        assertGt(rc.rateOf(address(vBig)), 0, "bootstrap side still emits");
    }

    function test_budget_override_replaces_vault_schedule() public {
        vault.setEmission(1, 0);
        em.configureAssets(sup, bor);
        assertEq(rc.rateOf(address(aBig)), 0, "no budget, no emission");

        uint256 tail = 1_000_000e18;
        em.setBudgetOverride(1, tail);
        uint256 rt = _remaining();
        assertEq(rc.rateOf(address(aBig)), uint88(tail / 2 * 1_000_000 / 1_010_000 / rt), "tail budget applied");
    }

    function test_rollover_added_on_top() public {
        em.configureAssets(sup, bor);
        uint256 before = rc.rateOf(address(aBig));

        vm.prank(address(rc));
        em.updateEmissionWithRollover(1, BUDGET / 2);
        assertGt(rc.rateOf(address(aBig)), before, "rollover raises rates");
    }

    function test_split_respected() public {
        strategy.setSplit(7000);
        em.configureAssets(sup, bor);
        uint256 rt = _remaining();
        uint256 supTotal = (uint256(rc.rateOf(address(aBig))) + rc.rateOf(address(aSmall))) * rt;
        uint256 borTotal = (uint256(rc.rateOf(address(vBig))) + rc.rateOf(address(vDust))) * rt;
        assertApproxEqRel(supTotal * 3, borTotal * 7, 0.001e18, "70/30 split");
    }

    function test_onlyOwner_and_onlyRC_gates() public {
        vm.prank(address(0xBEEF));
        vm.expectRevert();
        em.configureAssets(sup, bor);

        vm.prank(address(0xBEEF));
        vm.expectRevert(EmissionManagerV2.UnauthorizedCaller.selector);
        em.updateEmissionWithRollover(1, 1);

        vm.prank(address(0xBEEF));
        vm.expectRevert();
        em.setBudgetOverride(1, 1);
    }

    function test_removed_asset_zeroed() public {
        em.configureAssets(sup, bor);
        assertGt(rc.rateOf(address(vDust)), 0);

        address[] memory borSlim = new address[](1);
        borSlim[0] = address(vBig);
        em.configureAssets(sup, borSlim);
        assertEq(rc.rateOf(address(vDust)), 0, "removed pool zeroed");
    }

    function test_setStrategy_setOracle_rotation() public {
        MockStrategy strat2 = new MockStrategy();
        strat2.setSplit(8000);
        em.setStrategy(address(strat2));
        assertEq(address(em.strategy()), address(strat2));
        assertEq(em.emissionSplitBps(), 8000, "split reads the new strategy");

        em.configureAssets(sup, bor);
        assertGt(em.assetTvl(address(aBig)), 0, "tvl via old oracle");
        MockOracle oracle2 = new MockOracle();
        em.setOracle(address(oracle2));
        assertEq(address(em.oracle()), address(oracle2));

        assertEq(em.assetTvl(address(aBig)), 0, "tvl reads the new oracle");

        vm.expectRevert();
        em.setStrategy(address(0));
        vm.expectRevert();
        em.setOracle(address(0));

        vm.prank(address(0xBEEF));
        vm.expectRevert();
        em.setStrategy(address(strat2));
        vm.prank(address(0xBEEF));
        vm.expectRevert();
        em.setOracle(address(oracle2));
    }
}
