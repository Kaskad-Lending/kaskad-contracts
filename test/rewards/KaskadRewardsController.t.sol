// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {MockAaveOracle} from "../BaseTest.t.sol";
import {KSKD} from "../../src/KSKD.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {ITransferStrategyBase} from "@aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {AggregatorInterface} from "@aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";

contract KaskadRewardsControllerTest is Test {
    KaskadRewardsController internal controller;
    MockAaveOracle internal oracle;
    KSKD internal kskd;
    MockRewardsStrategy internal strategy;
    MockScaledAsset internal asset;

    uint256[] internal distributedEpochs;
    uint256 internal lastRolloverEpoch;
    uint256 internal lastRolloverAmount;
    uint256 internal rolloverCalls;

    address internal callbackAsset;
    address internal callbackUser;
    uint256 internal callbackTotalSupply;
    uint256 internal callbackUserBalance;

    function setUp() public {
        oracle = new MockAaveOracle();
        strategy = new MockRewardsStrategy();
        kskd = new KSKD("Kaskad", "KSKD", address(this), address(this), address(this), address(this));
        asset = new MockScaledAsset();

        controller =
            new KaskadRewardsController(address(this), address(oracle), address(strategy), address(kskd), block.timestamp, 30 days, address(this));
        controller.initialize(address(this));
    }

    function testRecordUndistributedUsesCurrentEpochBucket() public {
        controller.recordUndistributed(address(kskd), 100);
        assertEq(controller.getUndistributed(0, address(kskd)), 100);

        vm.warp(block.timestamp + 61 days);
        controller.recordUndistributed(address(kskd), 50);

        assertEq(controller.getUndistributed(0, address(kskd)), 100);
        assertEq(controller.getUndistributed(2, address(kskd)), 50);
    }

    function testRecordUndistributedUnauthorized() public {
        vm.prank(address(0xB));
        vm.expectRevert(KaskadRewardsController.ActivityTrackerUnauthorized.selector);
        controller.recordUndistributed(address(kskd), 1 ether);
    }

    function testHandleActionAutoSyncsMissedEpochs() public {
        controller.recordUndistributed(address(kskd), 250 ether);

        vm.warp(block.timestamp + 61 days);

        vm.prank(address(asset));
        controller.handleAction(address(0xB), 10 ether, 5 ether);

        assertEq(distributedEpochs.length, 2);
        assertEq(distributedEpochs[0], 0);
        assertEq(distributedEpochs[1], 1);
        assertEq(controller.nextEpochToProcess(), 2);
        assertEq(controller.getUndistributed(0, address(kskd)), 0);
        assertEq(controller.getRecycledForEpoch(2, address(kskd)), 250 ether);
        assertEq(lastRolloverEpoch, 2);
        assertEq(lastRolloverAmount, 250 ether);
        assertEq(callbackAsset, address(asset));
        assertEq(callbackUser, address(0xB));
        assertEq(callbackTotalSupply, 10 ether);
        assertEq(callbackUserBalance, 5 ether);
    }

    function testClaimRewardsToSelfAutoSyncsBeforeClose() public {
        controller.recordUndistributed(address(kskd), 300 ether);

        controller.configureAssets(_singleRewardConfig(address(asset), address(kskd)));
        asset.setBalance(address(this), 1e18, 10e18);
        controller.recordAccruedReward(address(this), address(asset), address(kskd), 200);
        kskd.transfer(address(controller), 200);

        vm.warp(block.timestamp + 31 days);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        uint256 claimed = controller.claimRewardsToSelf(assets, type(uint256).max, address(kskd));

        assertEq(claimed, 200);
        assertEq(distributedEpochs.length, 1);
        assertEq(distributedEpochs[0], 0);
        assertEq(lastRolloverEpoch, 1);
        assertEq(lastRolloverAmount, 300 ether);
    }

    function testInitializeZeroReverts() public {
        KaskadRewardsController ctrl = new KaskadRewardsController(
            address(this), address(oracle), address(strategy), address(kskd), block.timestamp, 30 days, address(this)
        );
        vm.expectRevert(KaskadRewardsController.ActivityTrackerZeroAddress.selector);
        ctrl.initialize(address(0));
    }

    function _singleRewardConfig(address asset_, address reward_)
        internal
        view
        returns (RewardsDataTypes.RewardsConfigInput[] memory config)
    {
        config = new RewardsDataTypes.RewardsConfigInput[](1);
        config[0] = RewardsDataTypes.RewardsConfigInput({
            emissionPerSecond: 0,
            totalSupply: 0,
            distributionEnd: uint32(block.timestamp + 365 days),
            asset: asset_,
            reward: reward_,
            transferStrategy: ITransferStrategyBase(address(0)),
            rewardOracle: AggregatorInterface(address(0))
        });
    }

    function updateEmissionWithRollover(uint256 epoch, uint256 amount) external {
        lastRolloverEpoch = epoch;
        lastRolloverAmount = amount;
        rolloverCalls++;
    }

    function maybeDistributeEpoch(uint256 epoch) external returns (bool) {
        distributedEpochs.push(epoch);
        return true;
    }

    function closeUserEpochs(address[] calldata, address) external {}

    function handleAction(address asset_, address user, uint256 totalSupply, uint256 userBalance) external {
        callbackAsset = asset_;
        callbackUser = user;
        callbackTotalSupply = totalSupply;
        callbackUserBalance = userBalance;
    }
}

contract MockScaledAsset {
    mapping(address => uint256) public _balances;
    uint256 public _totalSupply;

    function decimals() external pure returns (uint8) {
        return 18;
    }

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
