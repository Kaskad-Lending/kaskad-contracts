// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {MockAaveOracle} from "../BaseTest.t.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {ITransferStrategyBase} from "@aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {AggregatorInterface} from "@aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";

contract M03PitTwabIndexDriftTest is Test {
    uint256 internal constant DURATION = 30 days;
    uint88 internal constant INITIAL_RATE = 1e18;
    uint88 internal constant ROLLOVER_RATE = 2e18;

    address internal alice = address(0xA11CE);

    uint256 internal startTs;
    PitStrategy internal strategy;
    ERC20Mintable internal reward;
    PitScaledToken internal asset;
    PitEmissionManager internal manager;
    PitRewardsHarness internal controller;
    KaskadActivityTracker internal tracker;

    function setUp() public {
        startTs = 100 days;
        vm.warp(startTs);

        strategy = new PitStrategy();
        reward = new ERC20Mintable("KSKD", "KSKD", 18);
        asset = new PitScaledToken();
        manager = new PitEmissionManager();

        controller = new PitRewardsHarness(
            address(manager),
            address(new MockAaveOracle()),
            address(strategy),
            address(reward),
            startTs,
            DURATION,
            address(this),
            address(this)
        );
        tracker = new KaskadActivityTracker(strategy, controller, startTs, DURATION, address(this));

        controller.initialize(address(tracker));
        manager.setTarget(controller, tracker, address(asset), address(reward), ROLLOVER_RATE);
        controller.seedAsset(
            address(asset), address(reward), 18, INITIAL_RATE, uint32(startTs), uint32(startTs + 365 days)
        );

        asset.setBalance(alice, 100 ether);
        asset.setTotalSupply(100 ether);
        strategy.setSupplierEligibleSince(alice, uint64(startTs));

        vm.prank(address(controller));
        tracker.handleAction(address(asset), alice, 100 ether, 100 ether);
    }

    function testIdealSyncSnapshotsMissedEpochsWithTwabBeforeRolloverRateUpdate() public {
        vm.warp(startTs + DURATION / 2);
        asset.setTotalSupply(300 ether);
        vm.prank(address(controller));
        tracker.handleAction(address(asset), alice, 100 ether, 100 ether);

        vm.prank(address(tracker));
        controller.recordUndistributed(address(reward), 30 ether);

        vm.warp(startTs + 3 * DURATION + 1);
        controller.syncEpochs(0);

        uint256 epoch0TwabSupply = 200 ether;
        uint256 epochLaterSupply = 300 ether;
        uint256 delta0 = (uint256(INITIAL_RATE) * DURATION * 1e18) / epoch0TwabSupply;
        uint256 deltaLater = (uint256(INITIAL_RATE) * DURATION * 1e18) / epochLaterSupply;
        uint256 pointInTimeDelta0 = (uint256(INITIAL_RATE) * DURATION * 1e18) / asset.scaledTotalSupply();

        uint256 snap0 = tracker.epochIndexSnapshot(address(asset), address(reward), 0);
        uint256 snap1 = tracker.epochIndexSnapshot(address(asset), address(reward), 1);
        uint256 snap2 = tracker.epochIndexSnapshot(address(asset), address(reward), 2);

        assertEq(manager.updateCalls(), 1, "rollover rate update must run once");
        assertEq(manager.snapshotEpochBeforeRateUpdate(), 3, "all missed epochs must be snapshotted first");
        assertEq(tracker.lastSnapshotEpoch(address(asset), address(reward)), 3, "snapshot cursor must catch up");
        assertEq(snap0, delta0, "epoch 0 must use TWAB totalSupply");
        assertEq(snap1, delta0 + deltaLater, "epoch 1 must have its own index delta");
        assertEq(snap2, delta0 + 2 * deltaLater, "epoch 2 must have its own index delta");
        assertGt(snap0, pointInTimeDelta0, "TWAB divisor must differ from point-in-time supply");
        assertLt(snap0, snap1, "snapshots must not collapse");
        assertLt(snap1, snap2, "snapshots must not collapse");
    }

    function testBadOrderRevertsInsteadOfAcceptingPastSnapshotAfterLiveRateUpdate() public {
        vm.warp(startTs + 3 * DURATION + 1);
        manager.forceRateUpdate();

        bytes memory expected = abi.encodeWithSelector(
            KaskadRewardsController.EpochSnapshotOutOfOrder.selector,
            address(asset),
            address(reward),
            block.timestamp,
            startTs + DURATION
        );

        vm.prank(address(controller));
        vm.expectRevert(expected);
        tracker.snapshotPreviousEpochs();

        assertEq(tracker.epochIndexSnapshot(address(asset), address(reward), 0), 0, "bad snapshot must roll back");
    }

    function testSyncWithoutRolloverDoesNotForceSnapshotsOrRateUpdates() public {
        vm.warp(startTs + 2 * DURATION + 1);
        controller.syncEpochs(0);

        (,, uint256 lastUpdateTimestamp,) = controller.getRewardsData(address(asset), address(reward));
        assertEq(manager.updateCalls(), 0, "no rollover must not update live rate");
        assertEq(tracker.lastSnapshotEpoch(address(asset), address(reward)), 0, "no rollover sync must stay neutral");
        assertEq(lastUpdateTimestamp, startTs, "reward index timestamp must stay unchanged");
    }

    function testConfigureAssetsSnapshotsFinishedEpochsBeforeAaveConfigUpdate() public {
        vm.warp(startTs + 2 * DURATION + 7);
        manager.forceConfigure(3e18, uint32(startTs + 365 days));

        uint256 snap0 = tracker.epochIndexSnapshot(address(asset), address(reward), 0);
        uint256 snap1 = tracker.epochIndexSnapshot(address(asset), address(reward), 1);
        (, uint256 emissionPerSecond,,) = controller.getRewardsData(address(asset), address(reward));

        assertEq(tracker.lastSnapshotEpoch(address(asset), address(reward)), 2, "configure must snapshot first");
        assertGt(snap0, 0, "epoch 0 snapshot must exist");
        assertGt(snap1, snap0, "epoch snapshots must stay ordered");
        assertEq(emissionPerSecond, 3e18, "new config must still apply");
    }
}

contract PitRewardsHarness is KaskadRewardsController {
    constructor(
        address emissionManager,
        address oracle,
        address strategy,
        address kskdToken,
        uint256 epochStartTimestamp,
        uint256 epochDuration,
        address admin,
        address pauser
    )
        KaskadRewardsController(
            emissionManager, oracle, strategy, kskdToken, epochStartTimestamp, epochDuration, admin, pauser
        )
    {}

    function seedAsset(
        address asset,
        address reward,
        uint8 decimals_,
        uint88 emissionPerSecond,
        uint32 lastUpdateTimestamp,
        uint32 distributionEnd
    ) external {
        RewardsDataTypes.AssetData storage assetData = _assets[asset];
        if (assetData.decimals == 0) {
            _assetsList.push(asset);
        }
        assetData.decimals = decimals_;

        RewardsDataTypes.RewardData storage rewardData = assetData.rewards[reward];
        if (rewardData.lastUpdateTimestamp == 0) {
            assetData.availableRewards[assetData.availableRewardsCount] = reward;
            assetData.availableRewardsCount++;
        }
        if (!_isRewardEnabled[reward]) {
            _isRewardEnabled[reward] = true;
            _rewardsList.push(reward);
        }

        rewardData.emissionPerSecond = emissionPerSecond;
        rewardData.lastUpdateTimestamp = lastUpdateTimestamp;
        rewardData.distributionEnd = distributionEnd;
        _registerRewardActivation(asset, reward);
    }
}

contract PitEmissionManager {
    PitRewardsHarness public controller;
    KaskadActivityTracker public tracker;
    address public asset;
    address public reward;
    uint88 public rolloverRate;
    uint256 public updateCalls;
    uint256 public snapshotEpochBeforeRateUpdate;

    function setTarget(
        PitRewardsHarness controller_,
        KaskadActivityTracker tracker_,
        address asset_,
        address reward_,
        uint88 rolloverRate_
    ) external {
        controller = controller_;
        tracker = tracker_;
        asset = asset_;
        reward = reward_;
        rolloverRate = rolloverRate_;
    }

    function maybeDistributeEpoch(uint256) external pure returns (bool) {
        return true;
    }

    function updateEmissionWithRollover(uint256, uint256) external {
        updateCalls++;
        snapshotEpochBeforeRateUpdate = tracker.lastSnapshotEpoch(asset, reward);
        _setEmissionRate(rolloverRate);
    }

    function forceRateUpdate() external {
        snapshotEpochBeforeRateUpdate = tracker.lastSnapshotEpoch(asset, reward);
        _setEmissionRate(rolloverRate);
    }

    function forceConfigure(uint88 emissionPerSecond, uint32 distributionEnd) external {
        RewardsDataTypes.RewardsConfigInput[] memory config = new RewardsDataTypes.RewardsConfigInput[](1);
        config[0] = RewardsDataTypes.RewardsConfigInput({
            emissionPerSecond: emissionPerSecond,
            totalSupply: 0,
            distributionEnd: distributionEnd,
            asset: asset,
            reward: reward,
            transferStrategy: ITransferStrategyBase(address(0)),
            rewardOracle: AggregatorInterface(address(0))
        });
        controller.configureAssets(config);
    }

    function _setEmissionRate(uint88 emissionPerSecond) internal {
        address[] memory rewards = new address[](1);
        rewards[0] = reward;
        uint88[] memory rates = new uint88[](1);
        rates[0] = emissionPerSecond;
        controller.setEmissionPerSecond(asset, rewards, rates);
    }
}

contract PitScaledToken {
    mapping(address => uint256) internal balances;
    uint256 internal totalSupply_;

    function decimals() external pure returns (uint8) {
        return 18;
    }

    function setBalance(address user, uint256 balance) external {
        balances[user] = balance;
    }

    function setTotalSupply(uint256 totalSupply) external {
        totalSupply_ = totalSupply;
    }

    function scaledBalanceOf(address user) external view returns (uint256) {
        return balances[user];
    }

    function scaledTotalSupply() external view returns (uint256) {
        return totalSupply_;
    }
}

contract PitStrategy is IKaskadStrategy {
    mapping(address => uint64) internal supplierSince;
    uint16 public emissionSplitBps = 10_000;
    uint16 public supplierUptimeThresholdBps;
    uint16 public borrowerUptimeThresholdBps;
    uint16 public undistributedToNextEpochBps = 10_000;

    function setSupplierEligibleSince(address user, uint64 timestamp) external {
        supplierSince[user] = timestamp;
    }

    function applyDecision(DecisionParams.Decision, uint16) external override {}

    function syncParticipation(address) external override {}

    function syncForVoting(address) external override {}

    function notifyVote(address) external override {}

    function resetSupplierEligibility(address account) external override {
        supplierSince[account] = 0;
    }

    function resetBorrowerEligibility(address) external override {}

    function setActivityTracker(address) external override {}

    function votingWeight(address) external pure override returns (uint256) {
        return 0;
    }

    function isEligibleSupplier(address user, uint256) external view override returns (bool) {
        return supplierSince[user] != 0;
    }

    function isEligibleBorrower(address, uint256) external pure override returns (bool) {
        return false;
    }

    function getProtocolTVL() external pure override returns (uint256) {
        return 0;
    }

    function userEpochState(address user)
        external
        view
        override
        returns (uint256, uint256, uint256, uint64, uint64, uint64, bool, bool)
    {
        uint64 since = supplierSince[user];
        return (0, 0, 0, since, 0, 0, since != 0, false);
    }

    function cashflowToVotersBpsGov() external pure override returns (uint16) {
        return 0;
    }

    function supplyAdjustmentShareBpsGov() external pure override returns (uint16) {
        return 0;
    }

    function coreFundingShareBpsGov() external pure override returns (uint16) {
        return 0;
    }

    function milestoneTvlVsVestedBps() external pure override returns (uint16) {
        return 0;
    }

    function cachedTVL() external pure override returns (uint256) {
        return 0;
    }

    function supplierDepositMinUsd() external pure override returns (uint256) {
        return 0;
    }
}
