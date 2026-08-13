// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KaskadRewardsController, IKaskadRewardsIndexSource} from "../../src/KaskadRewardsController.sol";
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
    uint256 internal closeCalls;
    uint256 internal trackerHandleCalls;
    uint256 internal snapshotCalls;
    bool internal closeBeforeRollover;
    bool internal handleBeforeRollover;
    bool internal snapshotBeforeRollover;

    address internal callbackAsset;
    address internal callbackUser;
    uint256 internal callbackTotalSupply;
    uint256 internal callbackUserBalance;
    address internal lastActivationAsset;
    address internal lastActivationReward;
    uint256 internal lastActivationEpoch;
    uint256 internal lastActivationIndex;
    uint256 internal activationCalls;

    function setUp() public {
        oracle = new MockAaveOracle();
        strategy = new MockRewardsStrategy();
        kskd = new KSKD(address(this));
        asset = new MockScaledAsset();

        controller = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            30 days,
            address(this),
            address(this)
        );
        controller.initialize(address(this));
    }

    function testRecordUndistributedUsesCurrentEpochBucket() public {
        controller.recordUndistributed(address(kskd), 100);
        assertEq(controller.undistributedPerEpoch(0, address(kskd)), 100);

        vm.warp(block.timestamp + 61 days);
        controller.recordUndistributed(address(kskd), 50);

        assertEq(controller.undistributedPerEpoch(0, address(kskd)), 100);
        assertEq(controller.undistributedPerEpoch(2, address(kskd)), 50);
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
        assertEq(controller.undistributedPerEpoch(0, address(kskd)), 0);
        assertEq(controller.recycledForEpoch(2, address(kskd)), 250 ether);
        assertEq(lastRolloverEpoch, 2);
        assertEq(lastRolloverAmount, 250 ether);
        assertEq(callbackAsset, address(asset));
        assertEq(callbackUser, address(0xB));
        assertEq(callbackTotalSupply, 10 ether);
        assertEq(callbackUserBalance, 5 ether);
    }

    function testHandleActionTrackerRunsBeforeRolloverRateUpdate() public {
        controller.recordUndistributed(address(kskd), 250 ether);

        vm.warp(block.timestamp + 61 days);

        vm.prank(address(asset));
        controller.handleAction(address(0xB), 10 ether, 5 ether);

        assertTrue(handleBeforeRollover, "tracker handleAction must run before rollover rate update");
        assertTrue(snapshotBeforeRollover, "snapshot hook must run before rollover rate update");
    }

    function testSyncEpochsSnapshotsBeforeRolloverRateUpdate() public {
        controller.recordUndistributed(address(kskd), 250 ether);

        vm.warp(block.timestamp + 61 days);
        controller.syncEpochs(0);

        assertTrue(snapshotBeforeRollover, "sync must snapshot previous epochs before rollover rate update");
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
        assertTrue(closeBeforeRollover, "closeUserEpochs must run before rollover rate update");
        assertTrue(snapshotBeforeRollover, "snapshot hook must run before rollover rate update");
    }

    function testInitializeZeroReverts() public {
        KaskadRewardsController ctrl = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            30 days,
            address(this),
            address(this)
        );
        vm.expectRevert(KaskadRewardsController.ActivityTrackerZeroAddress.selector);
        ctrl.initialize(address(0));
    }

    function testInitializeRejectsEoaTracker() public {
        KaskadRewardsController ctrl = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            30 days,
            address(this),
            address(this)
        );
        vm.expectRevert(KaskadRewardsController.ActivityTrackerInvalidAddress.selector);
        ctrl.initialize(address(0xA11CE));
    }

    function testInitialRewardActivationStartsAtEpochZero() public {
        controller.configureAssets(_singleRewardConfig(address(asset), address(kskd)));

        assertTrue(controller.rewardActivationRegistered(address(asset), address(kskd)));
        assertEq(controller.rewardActivationEpoch(address(asset), address(kskd)), 0);
        assertEq(controller.rewardActivationIndex(address(asset), address(kskd)), 0);
        assertEq(activationCalls, 1);
        assertEq(lastActivationAsset, address(asset));
        assertEq(lastActivationReward, address(kskd));
        assertEq(lastActivationEpoch, 0);
        assertEq(lastActivationIndex, 0);
    }

    function testNewRewardAfterStartActivatesNextEpochWithoutChangingExistingReward() public {
        controller.configureAssets(_singleRewardConfig(address(asset), address(kskd)));

        address newReward = address(0xCAFE);
        vm.warp(block.timestamp + 1 days);
        controller.configureAssets(_singleRewardConfig(address(asset), newReward));

        assertEq(controller.rewardActivationEpoch(address(asset), address(kskd)), 0);
        assertEq(controller.rewardActivationEpoch(address(asset), newReward), 1);
        assertEq(controller.rewardActivationIndex(address(asset), newReward), 0);
        assertEq(activationCalls, 2);
        assertEq(lastActivationAsset, address(asset));
        assertEq(lastActivationReward, newReward);
        assertEq(lastActivationEpoch, 1);
    }

    function testExistingRewardReconfigureDoesNotChangeActivation() public {
        controller.configureAssets(_singleRewardConfig(address(asset), address(kskd)));

        vm.warp(block.timestamp + 1 days);
        controller.configureAssets(_singleRewardConfig(address(asset), address(kskd)));

        assertEq(controller.rewardActivationEpoch(address(asset), address(kskd)), 0);
        assertEq(activationCalls, 1);
    }

    function testSeedRewardIndexContinuesPreviousSeries() public {
        KaskadRewardsController seedController = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            30 days,
            address(this),
            address(this)
        );
        seedController.configureAssets(_singleRewardConfig(address(asset), address(kskd)));

        address[] memory previousAssets = new address[](1);
        previousAssets[0] = address(asset);
        uint256 previousIndex = 7e27;
        address previousController = seedController.PREVIOUS_CONTROLLER();

        vm.mockCall(
            previousController, abi.encodeCall(IKaskadRewardsIndexSource.getAssetsList, ()), abi.encode(previousAssets)
        );
        vm.mockCall(
            previousController,
            abi.encodeCall(IKaskadRewardsIndexSource.getAssetIndex, (address(asset), address(kskd))),
            abi.encode(previousIndex, previousIndex)
        );

        seedController.seedRewardIndex();

        (uint256 seededIndex,, uint256 updatedAt,) = seedController.getRewardsData(address(asset), address(kskd));
        assertEq(seededIndex, previousIndex);
        assertEq(updatedAt, block.timestamp);
    }

    function testInitializeRegistersExistingActivationsConfiguredBeforeTracker() public {
        KaskadRewardsController lateController = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            30 days,
            address(this),
            address(this)
        );

        lateController.configureAssets(_singleRewardConfig(address(asset), address(kskd)));
        assertEq(activationCalls, 0);

        lateController.initialize(address(this));

        assertTrue(lateController.rewardActivationRegistered(address(asset), address(kskd)));
        assertEq(lateController.rewardActivationEpoch(address(asset), address(kskd)), 0);
        assertEq(activationCalls, 1);
        assertEq(lastActivationAsset, address(asset));
        assertEq(lastActivationReward, address(kskd));
        assertEq(lastActivationEpoch, 0);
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
        closeBeforeRollover = closeCalls > 0;
        handleBeforeRollover = trackerHandleCalls > 0;
        snapshotBeforeRollover = snapshotCalls > 0;
    }

    function maybeDistributeEpoch(uint256 epoch) external returns (bool) {
        distributedEpochs.push(epoch);
        return true;
    }

    function closeUserEpochs(address[] calldata, address) external {
        closeCalls++;
    }

    function handleAction(address asset_, address user, uint256 totalSupply, uint256 userBalance) external {
        trackerHandleCalls++;
        callbackAsset = asset_;
        callbackUser = user;
        callbackTotalSupply = totalSupply;
        callbackUserBalance = userBalance;
    }

    function snapshotPreviousEpochs() external {
        snapshotCalls++;
    }

    function registerRewardActivation(
        address asset_,
        address reward_,
        uint256 activationEpoch_,
        uint256 activationIndex_
    ) external {
        activationCalls++;
        lastActivationAsset = asset_;
        lastActivationReward = reward_;
        lastActivationEpoch = activationEpoch_;
        lastActivationIndex = activationIndex_;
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
