// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {RewardsDataTypes} from "../../lib/aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {
    ITransferStrategyBase
} from "../../lib/aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {
    AggregatorInterface
} from "../../lib/aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {KSKD} from "../../src/KSKD.sol";
import {KaskadGovernor} from "../../src/dao/KaskadGovernor.sol";
import {KaskadStrategy} from "../../src/dao/KaskadStrategy.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {StKSKDVault} from "../../src/pools/StKSKDVault.sol";
import {MockScaledToken, BaseTest} from "../BaseTest.t.sol";

contract StrategyWithCustomWeight is KaskadStrategy {
    mapping(address => uint256) internal customWeight;

    constructor(
        IERC20 basketToken_,
        KSKD kskd_,
        IPoolAddressesProvider provider_,
        address admin_,
        uint256 epochStartTimestamp,
        uint256 epochDuration
    ) KaskadStrategy(basketToken_, kskd_, provider_, admin_, epochStartTimestamp, epochDuration) {}

    function setVotingWeightFor(address account, uint256 weight) external onlyOwner {
        customWeight[account] = weight;
    }

    function votingWeight(address account) external view override returns (uint256) {
        return customWeight[account];
    }
}

contract GovernanceRewardsIntegrationTest is BaseTest {
    uint256 constant EPOCH_DURATION = 30 days;
    address internal user1 = address(0x100);
    address internal user2 = address(0x200);

    KSKD internal kskd;
    StrategyWithCustomWeight internal strategy;
    KaskadGovernor internal governor;
    KaskadRewardsController internal rewards;
    KaskadActivityTracker internal tracker;
    StKSKDVault internal stVault;
    MockScaledToken internal aToken;
    MockScaledToken internal vToken;

    function maybeDistributeEpoch(uint256) external returns (bool) {
        return false;
    }

    function updateEmissionWithRollover(uint256, uint256) external {}

    function setUp() public override {
        vm.warp(1_000_000);
        super.setUp();

        aToken = new MockScaledToken("aTOK", "aTOK", 18);
        vToken = new MockScaledToken("vTOK", "vTOK", 18);
        addReserve(address(token18), address(aToken), address(vToken), 1e8);
        aToken.mint(user1, 100 ether);
        aToken.mint(user2, 50 ether);
        aToken.mint(address(0xdead), 850 ether);

        kskd = new KSKD(address(this));
        stVault = new StKSKDVault(kskd, "Staked KSKD", "stKSKD", address(this));
        strategy = new StrategyWithCustomWeight(token18, kskd, provider, address(this), block.timestamp, EPOCH_DURATION);
        governor = new KaskadGovernor(strategy, address(this), block.timestamp, EPOCH_DURATION);

        rewards = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            EPOCH_DURATION,
            address(this),
            address(this)
        );

        strategy.initialize(governor, address(stVault));
        stVault.setLocker(address(strategy));
        _stakeForVoting(user1, 100 ether);
        _stakeForVoting(user2, 100 ether);

        tracker = new KaskadActivityTracker(strategy, rewards, block.timestamp, EPOCH_DURATION, address(this));
        strategy.setActivityTracker(address(tracker));
        rewards.initialize(address(tracker));

        _configureRewards();
    }

    function _stakeForVoting(address account, uint256 amount) internal {
        assertTrue(kskd.transfer(account, amount));
        vm.startPrank(account);
        kskd.approve(address(stVault), amount);
        stVault.stake(amount);
        vm.stopPrank();
    }

    function _configureRewards() internal {
        RewardsDataTypes.RewardsConfigInput[] memory config = new RewardsDataTypes.RewardsConfigInput[](1);
        config[0] = RewardsDataTypes.RewardsConfigInput({
            emissionPerSecond: uint88(1e18),
            totalSupply: 1e18,
            distributionEnd: uint32(block.timestamp + 100 days),
            asset: address(aToken),
            reward: address(kskd),
            transferStrategy: ITransferStrategyBase(address(0)),
            rewardOracle: AggregatorInterface(address(0))
        });
        rewards.configureAssets(config);
    }

    function testMultiUserDecisionAggregation() public {
        strategy.setVotingWeightFor(user1, 2);
        strategy.setVotingWeightFor(user2, 8);

        uint256 epochEnd = strategy.end(0);
        vm.warp(epochEnd + 1);

        vm.prank(user1);
        governor.vote(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 90);
        vm.prank(user2);
        governor.vote(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 110);

        vm.warp(epochEnd + governor.VOTING_WINDOW() + 1);
        uint16[10] memory results = governor.finalizeEpoch(0);

        assertEq(results[0], 106);
        assertEq(governor.epochDecision(0, DecisionParams.Decision.TVL_MIN_SUPPLY_USD), 106);
        assertEq(strategy.supplierDepositMinUsd(), uint256(106) * 1e8);
    }

    function testDecisionAppliesAndChangesEligibility() public {
        pool.setAccountData(user1, 90 * 1e8, 0, 0);

        vm.prank(address(tracker));
        strategy.syncParticipation(user1);
        assertFalse(strategy.isEligibleSupplier(user1, 0));

        strategy.setVotingWeightFor(user1, 1);
        strategy.setVotingWeightFor(user2, 1);

        uint256 epochEnd = strategy.end(0);

        vm.warp(epochEnd + 1);
        vm.prank(user1);
        governor.vote(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 85);
        vm.prank(user2);
        governor.vote(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 85);

        vm.warp(epochEnd + governor.VOTING_WINDOW() + 1);
        governor.finalizeEpoch(0);
        assertEq(strategy.supplierDepositMinUsd(), uint256(85) * 1e8);

        vm.prank(address(tracker));
        strategy.syncParticipation(user1);
        vm.warp(strategy.end(1) + 1);
        vm.prank(address(tracker));
        strategy.syncParticipation(user1);
        vm.warp(strategy.end(2) - 1);
        vm.prank(address(tracker));
        strategy.syncParticipation(user1);

        (uint256 epochId,,, uint64 supplierEligibleSince,,, bool supplierEligible,) = strategy.userEpochState(user1);
        assertEq(epochId, 2);
        assertTrue(supplierEligible);

        assertGt(supplierEligibleSince, 0);
        assertTrue(strategy.isEligibleSupplier(user1, 2));
    }

    function testRewardsFlowWithEligibility() public {
        pool.setAccountData(user1, 200 * 1e8, 0, 0);
        pool.setAccountData(user2, 50 * 1e8, 0, 0);

        uint256 epochEnd0 = strategy.end(0);
        vm.warp(epochEnd0 + 1);

        vm.prank(address(tracker));
        strategy.syncParticipation(user1);
        vm.prank(address(tracker));
        strategy.syncParticipation(user2);

        vm.warp(block.timestamp + 7 days);
        vm.prank(address(aToken));
        rewards.handleAction(user1, 1_000 ether, 100 ether);
        vm.prank(address(aToken));
        rewards.handleAction(user2, 1_000 ether, 50 ether);

        vm.warp(block.timestamp + 7 days);
        vm.prank(address(aToken));
        rewards.handleAction(user1, 1_000 ether, 100 ether);
        vm.prank(address(aToken));
        rewards.handleAction(user2, 1_000 ether, 50 ether);

        uint256 epochEnd1 = strategy.end(1);
        vm.warp(epochEnd1 + 1);

        address[] memory assets = new address[](1);
        assets[0] = address(aToken);
        tracker.closeUserEpochs(assets, user1);
        tracker.closeUserEpochs(assets, user2);

        assertTrue(kskd.transfer(address(rewards), 1_000_000 ether));

        vm.prank(user1);
        uint256 claimed1 = rewards.claimRewardsToSelf(assets, type(uint256).max, address(kskd));
        vm.prank(user2);
        uint256 claimed2 = rewards.claimRewardsToSelf(assets, type(uint256).max, address(kskd));

        assertGt(claimed1, 0);
        assertEq(claimed2, 0);
        assertEq(kskd.balanceOf(user1), claimed1);
        assertEq(kskd.balanceOf(user2), 0);
        assertGt(rewards.undistributedPerEpoch(2, address(kskd)), 0);
    }

    function testActivityTrackerHandleActionClosesStrategySnapshotsAcrossEpochBoundary() public {
        pool.setAccountData(user1, 200 * 1e8, 0, 0);

        vm.prank(address(aToken));
        rewards.handleAction(user1, 1_000 ether, 100 ether);

        (, uint256 initialSupplierBase,,,,,,) = strategy.userEpochState(user1);
        assertEq(initialSupplierBase, 200 * 1e8);
        assertEq(strategy.cachedTVL(), 1_000 * 1e8);

        vm.warp(strategy.end(0) + 1);
        pool.setAccountData(user1, 1, 0, 0);

        vm.prank(address(aToken));
        rewards.handleAction(user1, 1_000 ether, 1);

        (uint256 supplierBase,,,, bool snapshotRecorded) = strategy.votingSnapshots(user1, 0);
        assertEq(supplierBase, 200 * 1e8);
        assertTrue(snapshotRecorded);

        (uint256 protocolCollateral, uint256 protocolDebt, bool protocolRecorded) = strategy.protocolSnapshots(0);
        assertEq(protocolCollateral, 1_000 * 1e8);
        assertEq(protocolDebt, 0);
        assertTrue(protocolRecorded);

        (uint256 epochId, uint256 currentSupplierBase,,,,,,) = strategy.userEpochState(user1);
        assertEq(epochId, 1);
        assertEq(currentSupplierBase, 1);
    }
}
