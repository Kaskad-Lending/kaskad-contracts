// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {MockAaveOracle} from "../BaseTest.t.sol";
import {KSKD} from "../../src/KSKD.sol";

contract KaskadRewardsControllerTest is Test {
    KaskadRewardsController internal controller;
    MockAaveOracle internal oracle;
    KSKD internal kskd;
    MockRewardsStrategy internal strategy;
    address internal emissionManager = address(this);

    function setUp() public {
        oracle = new MockAaveOracle();
        strategy = new MockRewardsStrategy();
        kskd = new KSKD(
            "Kaskad",
            "KSKD",
            address(0x1),
            address(0x2),
            address(0x3),
            address(0x4)
        );
        controller = new KaskadRewardsController(
            emissionManager,
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            address(this)
        );
        controller.initialize(address(this));
    }

    function testRecordAndRecycleUndistributed() public {
        uint256 amount = 1_000 ether;
        vm.prank(address(0x1));
        kskd.transfer(address(controller), amount);
        controller.recordUndistributed(0, address(kskd), amount);
        vm.warp(block.timestamp + 31 days);
        controller.recycleUndistributed(0, address(kskd));
        uint256 toNext = (amount * strategy.undistributedToNextEpochBps()) /
            10000;
        assertEq(controller.getUndistributed(0, address(kskd)), amount);
        assertEq(kskd.balanceOf(address(controller)), toNext);
        vm.expectRevert(KaskadRewardsController.NothingToRecycle.selector);
        controller.recycleUndistributed(0, address(kskd));
    }

    function testRecordUndistributedUnauthorized() public {
        vm.prank(address(0xB));
        vm.expectRevert(
            KaskadRewardsController.ActivityTrackerUnauthorized.selector
        );
        controller.recordUndistributed(0, address(kskd), 1 ether);
    }

    function testRecordAccruedUnauthorized() public {
        vm.prank(address(0xB));
        vm.expectRevert(
            KaskadRewardsController.ActivityTrackerUnauthorized.selector
        );
        controller.recordAccruedReward(
            address(1),
            address(2),
            address(kskd),
            1
        );
    }

    function testRecycleTooEarly() public {
        controller.recordUndistributed(0, address(kskd), 1 ether);
        vm.expectRevert(KaskadRewardsController.EpochNotFinished.selector);
        controller.recycleUndistributed(0, address(kskd));
    }

    function testRecycleNothing() public {
        vm.warp(block.timestamp + 31 days);
        vm.expectRevert(KaskadRewardsController.NothingToRecycle.selector);
        controller.recycleUndistributed(0, address(kskd));
    }

    function testRecycleMultipleEpochs() public {
        uint256 amt = 500 ether;
        vm.prank(address(0x1));
        kskd.transfer(address(controller), amt * 2);
        controller.recordUndistributed(0, address(kskd), amt);
        controller.recordUndistributed(1, address(kskd), amt);
        vm.warp(block.timestamp + 31 days);
        controller.recycleUndistributed(0, address(kskd));
        vm.warp(block.timestamp + 31 days);
        controller.recycleUndistributed(1, address(kskd));
        assertGt(controller.recycledAmountPerEpoch(0, address(kskd)), 0);
        assertGt(controller.recycledAmountPerEpoch(1, address(kskd)), 0);
    }

    function testRecordUndistributedAccumulates() public {
        controller.recordUndistributed(0, address(kskd), 100);
        controller.recordUndistributed(0, address(kskd), 50);
        assertEq(controller.getUndistributed(0, address(kskd)), 150);
    }

    function testRecordAccruedAndClaimRewards() public {
        MockScaledAsset asset = new MockScaledAsset();
        address user = address(0xB);
        DummyActivityTracker dummy = new DummyActivityTracker();
        KaskadRewardsController ctrl = new KaskadRewardsController(
            emissionManager,
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            address(this)
        );
        ctrl.initialize(address(dummy));
        asset.setBalance(user, 1e18, 10e18);
        vm.prank(address(dummy));
        ctrl.recordAccruedReward(user, address(asset), address(kskd), 500);
        vm.prank(address(0x1));
        kskd.transfer(address(ctrl), 500);
        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        vm.prank(user);
        uint256 claimed = ctrl.claimRewards(
            assets,
            type(uint256).max,
            user,
            address(kskd)
        );
        assertEq(claimed, 500);
        assertEq(kskd.balanceOf(user), 500);
    }

    function testClaimRewardsToSelf() public {
        MockScaledAsset asset = new MockScaledAsset();
        address user = address(0xB);
        DummyActivityTracker dummy = new DummyActivityTracker();
        KaskadRewardsController ctrl = new KaskadRewardsController(
            emissionManager,
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            address(this)
        );
        ctrl.initialize(address(dummy));
        asset.setBalance(user, 1e18, 10e18);
        vm.prank(address(dummy));
        ctrl.recordAccruedReward(user, address(asset), address(kskd), 200);
        vm.prank(address(0x1));
        kskd.transfer(address(ctrl), 200);
        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        vm.prank(user);
        uint256 claimed = ctrl.claimRewardsToSelf(
            assets,
            type(uint256).max,
            address(kskd)
        );
        assertEq(claimed, 200);
        assertEq(kskd.balanceOf(user), 200);
    }

    function testInitializeZeroReverts() public {
        KaskadRewardsController ctrl = new KaskadRewardsController(
            emissionManager,
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            address(this)
        );
        vm.expectRevert(
            KaskadRewardsController.ActivityTrackerZeroAddress.selector
        );
        ctrl.initialize(address(0));
    }
}

contract DummyActivityTracker {
    function closeUserEpochs(address[] calldata, address) external {}
}

contract MockScaledAsset {
    mapping(address => uint256) public _balances;
    uint256 public _totalSupply;

    function setBalance(address user, uint256 bal, uint256 total) external {
        _balances[user] = bal;
        _totalSupply = total;
    }

    function scaledBalanceOf(address user) external view returns (uint256) {
        return _balances[user];
    }

    function scaledTotalSupply() external view returns (uint256) {
        return _totalSupply;
    }
}

contract MockRewardsStrategy {
    function undistributedToNextEpochBps() external pure returns (uint16) {
        return 10_000;
    }
}
