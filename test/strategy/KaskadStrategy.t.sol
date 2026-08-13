// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {KaskadStrategy} from "../../src/dao/KaskadStrategy.sol";
import {SupplyAdjustment} from "../../src/utils/SupplyAdjustment.sol";
import {KaskadGovernor} from "../../src/dao/KaskadGovernor.sol";
import {StKSKDVault} from "../../src/pools/StKSKDVault.sol";
import {KSKD} from "../../src/KSKD.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {BaseTest, MockScaledToken} from "../BaseTest.t.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";

contract KaskadStrategyTest is BaseTest {
    KaskadStrategy internal strategy;
    MockGovernorStrategy internal mockGov;
    ERC20Mintable internal basket;
    KSKD internal kskd;
    StKSKDVault internal stVault;
    MockScaledToken internal aToken;
    MockScaledToken internal vToken;
    address internal timelock = address(this);
    address internal user = address(0xBEEF);
    uint256 internal constant WEIGHT_PRECISION = 1e18;

    function setUp() public override {
        super.setUp();
        basket = new ERC20Mintable("Basket", "B", 18);
        kskd = new KSKD(address(this));
        aToken = new MockScaledToken("aToken", "aT", 18);
        vToken = new MockScaledToken("vToken", "vT", 18);
        addReserve(address(token18), address(aToken), address(vToken), 1e8);
        aToken.mint(address(this), 1_000 ether);
        vToken.mint(address(this), 500 ether);
        pool.setAccountData(user, 150 * 1e8, 80 * 1e8, 2000);
        mockGov = new MockGovernorStrategy();
        strategy = new KaskadStrategy(basket, kskd, provider, timelock, block.timestamp, 30 days);
        stVault = new StKSKDVault(kskd, "stKSKD", "STK", address(this));
        strategy.initialize(KaskadGovernor(address(mockGov)), address(stVault));
        stVault.setLocker(address(strategy));
        _stakeForVoting(user, 1_000 ether);
    }

    function _deployStrategyWithCurrentProvider() internal returns (KaskadStrategy deployed) {
        deployed = new KaskadStrategy(basket, kskd, provider, timelock, block.timestamp, 30 days);
        deployed.initialize(KaskadGovernor(address(mockGov)), address(stVault));
    }

    function _stakeForVoting(address account, uint256 amount) internal {
        kskd.transfer(account, amount);
        vm.startPrank(account);
        kskd.approve(address(stVault), amount);
        stVault.stake(amount);
        vm.stopPrank();
    }

    function _syncFromTracker(address tracker, address account) internal {
        vm.prank(tracker);
        strategy.syncParticipation(account);
    }

    function _advanceToEpoch(uint256 epoch) internal {
        vm.warp(strategy.start(epoch));
        mockGov.setEpoch(epoch);
    }

    function _expectedFullEpochWeight(
        uint256 collateralBase,
        uint256 debtBase,
        uint256 protocolCollateral,
        uint256 protocolDebt
    ) internal pure returns (uint256) {
        return (collateralBase * WEIGHT_PRECISION) / protocolCollateral + (debtBase * WEIGHT_PRECISION) / protocolDebt;
    }

    function _expectedVotingWeight(
        address account,
        uint256 epoch,
        uint256 collateralBase,
        uint256 debtBase,
        uint256 protocolCollateral,
        uint256 protocolDebt
    ) internal view returns (uint256) {
        uint256 tvlWeight = _expectedFullEpochWeight(collateralBase, debtBase, protocolCollateral, protocolDebt);
        uint256 snapshotTime = strategy.end(epoch) - 1;
        uint256 shares = stVault.balanceAt(account, snapshotTime);
        uint256 totalShares = stVault.totalSupplyAt(snapshotTime);
        if (tvlWeight == 0 || shares == 0 || totalShares == 0) return 0;
        uint256 duration = stVault.holdingDurationAt(account, snapshotTime);
        uint256 timeBoost = (duration * WEIGHT_PRECISION) / (duration + 180 days);
        uint256 stakeWeight = (((shares * WEIGHT_PRECISION) / totalShares) * timeBoost) / WEIGHT_PRECISION;
        return tvlWeight + stakeWeight;
    }

    function testApplyDecisionUpdatesFields() public {
        vm.prank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 115);
        assertEq(strategy.supplierDepositMinUsd(), 115 * 1e8);
        vm.prank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.DAO_KASPA_CORE_SHARE_BPS, 600);
        assertEq(strategy.coreFundingShareBpsGov(), 600);
        vm.expectRevert(KaskadStrategy.StrategyDecisionNotSupported.selector);
        vm.prank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.RESERVED, 0);
    }

    function testApplyDecisionRejectsOutOfRangeValues() public {
        vm.expectRevert(KaskadStrategy.StrategyValueOutOfBounds.selector);
        vm.prank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 84);

        vm.expectRevert(KaskadStrategy.StrategyValueOutOfBounds.selector);
        vm.prank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_UPTIME_BPS, 8749);
    }

    function testApplyDecisionOnlyGovernor() public {
        vm.expectRevert(KaskadStrategy.StrategyNotGovernor.selector);
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 100);
    }

    function testEligibilityCalculations() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        vm.prank(tracker);
        strategy.syncParticipation(user);
        vm.warp(block.timestamp + 28 days);
        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertTrue(strategy.isEligibleSupplier(user, mockGov.currentEpoch()));
        pool.setAccountData(user, 150 * 1e8, 120 * 1e8, 2000);
        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertTrue(strategy.isEligibleBorrower(user, mockGov.currentEpoch()));
    }

    function testEligibilityFailsForLowCollateral() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        pool.setAccountData(user, 10 * 1e8, 0, 0);
        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertFalse(strategy.isEligibleSupplier(user, mockGov.currentEpoch()));
    }

    function testEligibilityFailsForLowLtv() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        pool.setAccountData(user, 150 * 1e8, 10 * 1e8, 1000);
        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertFalse(strategy.isEligibleBorrower(user, mockGov.currentEpoch()));
    }

    function testApplyDecisionAllSupported() public {
        vm.startPrank(address(mockGov));
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 100);
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_UPTIME_BPS, 8750);
        strategy.applyDecision(DecisionParams.Decision.BORROWER_MIN_LTV_BPS, 1800);
        strategy.applyDecision(DecisionParams.Decision.BORROWER_MIN_UPTIME_BPS, 5200);
        strategy.applyDecision(DecisionParams.Decision.EMISSION_SUPPLIERS_SHARE_BPS, 4500);
        strategy.applyDecision(DecisionParams.Decision.UNDISTRIBUTED_TO_NEXT_EPOCH_BPS, 5000);
        strategy.applyDecision(DecisionParams.Decision.DAO_TVL_INCENTIVES_SHARE_BPS, 6000);
        strategy.applyDecision(DecisionParams.Decision.DAO_BURN_SHARE_BPS, 1700);
        strategy.applyDecision(DecisionParams.Decision.DAO_KASPA_CORE_SHARE_BPS, 600);
        strategy.applyDecision(DecisionParams.Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS, 5000);
        vm.stopPrank();
        assertEq(strategy.supplierDepositMinUsd(), 100 * 1e8);
        assertEq(strategy.supplierUptimeThresholdBps(), 8750);
        assertEq(strategy.borrowerLtvThresholdBps(), 1800);
        assertEq(strategy.borrowerUptimeThresholdBps(), 5200);
        assertEq(strategy.emissionSplitBps(), 4500);
        assertEq(strategy.undistributedToNextEpochBps(), 5000);
        assertEq(strategy.cashflowToVotersBpsGov(), 6000);
        assertEq(strategy.supplyAdjustmentShareBpsGov(), 1700);
        assertEq(strategy.coreFundingShareBpsGov(), 600);
        assertEq(strategy.milestoneTvlVsVestedBps(), 5000);
    }

    function testInitializeOnlyOnce() public {
        KaskadStrategy fresh = new KaskadStrategy(basket, kskd, provider, timelock, block.timestamp, 30 days);
        fresh.initialize(KaskadGovernor(address(mockGov)), address(0x99));

        vm.expectRevert();
        fresh.initialize(KaskadGovernor(address(mockGov)), address(0x99));
    }

    function testSetCoefficientsInvalidLambda() public {
        vm.prank(timelock);
        vm.expectRevert(KaskadStrategy.StrategyInvalidLambda.selector);
        strategy.setCoefficients(0, 1, 1);
    }

    function testDynamicProviderReferencesWorkInNormalCase() public {
        uint256 expectedTvl = 1_000 * 1e8;

        assertEq(address(strategy.priceOracle()), address(oracle));
        assertEq(address(strategy.dataProvider()), address(dataProvider));
        assertEq(strategy.getProtocolTVL(), expectedTvl);

        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        vm.prank(tracker);
        strategy.syncParticipation(user);
        assertEq(strategy.cachedTVL(), expectedTvl);

        _advanceToEpoch(1);
        vm.prank(address(mockGov));
        strategy.syncForVoting(user);
        assertEq(
            strategy.votingWeight(user), _expectedVotingWeight(user, 0, 150 * 1e8, 80 * 1e8, expectedTvl, 500 * 1e8)
        );
    }

    function testMilestoneSourceParticipationPublicData() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        vm.prank(tracker);
        strategy.syncParticipation(user);

        _advanceToEpoch(1);
        vm.prank(address(mockGov));
        strategy.syncForVoting(user);

        assertEq(strategy.getProtocolTVL(), 1_000 * 1e8);
        assertEq(strategy.cachedTVL(), 1_000 * 1e8);
        assertEq(strategy.getProtocolDebt(), 500 * 1e8);
        assertEq(strategy.cachedDebt(), 500 * 1e8);
        assertEq(strategy.userLastLtvBps(user), 2000);

        assertEq(strategy.reserveCount(), 1);
        assertEq(strategy.reserveList(0), address(token18));

        (
            uint256 epochId,
            uint256 supplierBase,
            uint256 borrowerBase,
            uint64 supplierEligibleSince,
            uint64 borrowerEligibleSince,
            uint64 lastSyncTimestamp,
            bool supplierEligible,
            bool borrowerEligible
        ) = strategy.userEpochState(user);
        assertEq(epochId, mockGov.currentEpoch());
        assertEq(supplierBase, 150 * 1e8);
        assertEq(borrowerBase, 80 * 1e8);
        assertGt(supplierEligibleSince, 0);
        assertGt(borrowerEligibleSince, 0);
        assertEq(lastSyncTimestamp, strategy.start(0));
        assertTrue(supplierEligible);
        assertTrue(borrowerEligible);
        assertEq(strategy.lifetimeVotes(user), 0);
        assertEq(
            strategy.votingWeight(user), _expectedVotingWeight(user, 0, 150 * 1e8, 80 * 1e8, 1_000 * 1e8, 500 * 1e8)
        );
    }

    function testAaveReferenceRotationKeepsCriticalPathsAliveWhenOldContractsRevert() public {
        ToggleAaveOracle oldOracle = new ToggleAaveOracle(provider);
        oldOracle.setAssetPrice(address(token18), 1e8);

        ToggleDataProvider oldDataProvider = new ToggleDataProvider();
        oldDataProvider.setReserveTokens(address(token18), address(aToken), address(vToken));

        provider.setPriceOracle(address(oldOracle));
        provider.setPoolDataProvider(address(oldDataProvider));

        KaskadStrategy rotatingStrategy = _deployStrategyWithCurrentProvider();
        assertEq(rotatingStrategy.getProtocolTVL(), 1_000 * 1e8);

        MockScaledToken newAToken = new MockScaledToken("newAToken", "naT", 18);
        MockScaledToken newVToken = new MockScaledToken("newVToken", "nvT", 18);
        newAToken.mint(address(this), 2_000 ether);
        newVToken.mint(address(this), 750 ether);

        ToggleAaveOracle newOracle = new ToggleAaveOracle(provider);
        newOracle.setAssetPrice(address(token18), 2e8);

        ToggleDataProvider newDataProvider = new ToggleDataProvider();
        newDataProvider.setReserveTokens(address(token18), address(newAToken), address(newVToken));

        provider.setPriceOracle(address(newOracle));
        provider.setPoolDataProvider(address(newDataProvider));
        oldOracle.setShouldRevert(true);
        oldDataProvider.setShouldRevert(true);

        uint256 expectedRotatedTvl = 4_000 * 1e8;
        assertEq(address(rotatingStrategy.priceOracle()), address(newOracle));
        assertEq(address(rotatingStrategy.dataProvider()), address(newDataProvider));
        assertEq(rotatingStrategy.getProtocolTVL(), expectedRotatedTvl);

        address tracker = address(0xAC2);
        rotatingStrategy.setActivityTracker(tracker);

        vm.prank(tracker);
        rotatingStrategy.syncParticipation(user);
        assertEq(rotatingStrategy.cachedTVL(), expectedRotatedTvl);

        _advanceToEpoch(1);
        vm.prank(address(mockGov));
        rotatingStrategy.syncForVoting(user);
        assertEq(
            rotatingStrategy.votingWeight(user),
            _expectedVotingWeight(user, 0, 150 * 1e8, 80 * 1e8, expectedRotatedTvl, 1_500 * 1e8)
        );
    }

    function testProviderLookupKeepsSentinelProtection() public {
        provider.setPriceOracleSentinel(address(new BlockingSentinel()));

        vm.expectRevert(KaskadStrategy.StrategyOracleSentinelCheckFailed.selector);
        strategy.getProtocolTVL();
    }

    function testProviderLookupRejectsZeroOracleAndDataProvider() public {
        provider.setPriceOracle(address(0));

        vm.expectRevert(KaskadStrategy.StrategyZeroAddress.selector);
        strategy.getProtocolTVL();

        provider.setPriceOracle(address(oracle));
        provider.setPoolDataProvider(address(0));

        vm.expectRevert(KaskadStrategy.StrategyZeroAddress.selector);
        strategy.getProtocolTVL();
    }

    function testVotingWeightUsesPreviousEpochSnapshotAfterDustCurrentEpoch() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);
        _syncFromTracker(tracker, user);
        _advanceToEpoch(1);

        uint256 dustedCollateral = 150 * 1e8 + 1;
        pool.setAccountData(user, dustedCollateral, 80 * 1e8, 2000);
        _syncFromTracker(tracker, user);

        (
            uint256 supplierBase,
            uint256 userLtvBps,
            uint64 supplierEligibleSince,
            uint64 borrowerEligibleSince,
            bool recorded
        ) = strategy.votingSnapshots(user, 0);
        assertEq(supplierBase, 150 * 1e8);
        assertEq(userLtvBps, 2000);
        assertGt(supplierEligibleSince, 0);
        assertGt(borrowerEligibleSince, 0);
        assertTrue(recorded);

        vm.prank(address(mockGov));
        strategy.syncForVoting(user);

        assertEq(
            strategy.votingWeight(user), _expectedVotingWeight(user, 0, 150 * 1e8, 80 * 1e8, 1_000 * 1e8, 500 * 1e8)
        );

        (, uint256 currentSupplierBase,,,,,,) = strategy.userEpochState(user);
        assertEq(currentSupplierBase, dustedCollateral);
    }

    function testVotingWeightIgnoresCurrentProtocolTotalsAfterSnapshot() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);
        _syncFromTracker(tracker, user);
        _advanceToEpoch(1);

        aToken.mint(address(0xD00D), 9_000 ether);
        vToken.mint(address(0xD00D), 4_500 ether);

        vm.prank(address(mockGov));
        strategy.syncForVoting(user);

        (uint256 collateralBase, uint256 debtBase, bool recorded) = strategy.protocolSnapshots(0);
        assertEq(collateralBase, 1_000 * 1e8);
        assertEq(debtBase, 500 * 1e8);
        assertTrue(recorded);
        assertEq(strategy.cachedTVL(), 10_000 * 1e8);
        assertEq(strategy.cachedDebt(), 5_000 * 1e8);
        assertEq(
            strategy.votingWeight(user), _expectedVotingWeight(user, 0, 150 * 1e8, 80 * 1e8, 1_000 * 1e8, 500 * 1e8)
        );
    }

    function testCurrentDepositCannotCreatePastVotingWeight() public {
        address tracker = address(0xAC1);
        address lateUser = address(0xCAFE);
        strategy.setActivityTracker(tracker);
        _advanceToEpoch(1);
        pool.setAccountData(lateUser, 1_000 * 1e8, 500 * 1e8, 2000);
        _syncFromTracker(tracker, lateUser);

        (uint256 supplierBase,,,, bool recorded) = strategy.votingSnapshots(lateUser, 0);
        assertEq(supplierBase, 0);
        assertTrue(recorded);

        vm.prank(address(mockGov));
        strategy.syncForVoting(lateUser);

        assertEq(strategy.votingWeight(lateUser), 0);
        (, uint256 currentSupplierBase, uint256 currentBorrowerBase,,,,,) = strategy.userEpochState(lateUser);
        assertEq(currentSupplierBase, 1_000 * 1e8);
        assertEq(currentBorrowerBase, 500 * 1e8);
    }

    function testCurrentWithdrawalKeepsPastSnapshotAndZerosNextEpochTvl() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);
        _syncFromTracker(tracker, user);
        _advanceToEpoch(1);

        pool.setAccountData(user, 0, 0, 0);
        _syncFromTracker(tracker, user);

        vm.prank(address(mockGov));
        strategy.syncForVoting(user);
        assertEq(
            strategy.votingWeight(user), _expectedVotingWeight(user, 0, 150 * 1e8, 80 * 1e8, 1_000 * 1e8, 500 * 1e8)
        );

        _advanceToEpoch(2);
        vm.prank(address(mockGov));
        strategy.syncForVoting(user);

        (uint256 supplierBase,,,, bool recorded) = strategy.votingSnapshots(user, 1);
        assertEq(supplierBase, 0);
        assertTrue(recorded);
        assertEq(strategy.votingWeight(user), 0);
    }

    function testSnapshotsRecordedForMissedEpochs() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);
        _syncFromTracker(tracker, user);
        _advanceToEpoch(3);

        vm.prank(address(mockGov));
        strategy.syncForVoting(user);

        (,,,, bool recorded0) = strategy.votingSnapshots(user, 0);
        (,,,, bool recorded1) = strategy.votingSnapshots(user, 1);
        (,,,, bool recorded2) = strategy.votingSnapshots(user, 2);
        (,,,, bool recorded3) = strategy.votingSnapshots(user, 3);
        assertTrue(recorded0);
        assertTrue(recorded1);
        assertTrue(recorded2);
        assertFalse(recorded3);
        assertEq(
            strategy.votingWeight(user), _expectedVotingWeight(user, 2, 150 * 1e8, 80 * 1e8, 1_000 * 1e8, 500 * 1e8)
        );
    }

    function testSnapshotEligibilityUsesSnapshotLtvNotLiveLtv() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);
        _syncFromTracker(tracker, user);
        _advanceToEpoch(1);

        pool.setAccountData(user, 150 * 1e8, 80 * 1e8, 1000);
        vm.prank(address(mockGov));
        strategy.syncForVoting(user);

        assertEq(strategy.userLastLtvBps(user), 1000);
        assertTrue(strategy.isEligibleBorrower(user, 0));
        assertEq(
            strategy.votingWeight(user), _expectedVotingWeight(user, 0, 150 * 1e8, 80 * 1e8, 1_000 * 1e8, 500 * 1e8)
        );

        (,,,,,,, bool borrowerEligible) = strategy.userEpochState(user);
        assertFalse(borrowerEligible);
    }

    function testStakeAfterSnapshotCannotCreateVotingWeight() public {
        address tracker = address(0xAC1);
        address lateStaker = address(0xDAD);
        strategy.setActivityTracker(tracker);
        pool.setAccountData(lateStaker, 150 * 1e8, 80 * 1e8, 2000);

        _syncFromTracker(tracker, lateStaker);
        _advanceToEpoch(1);
        _stakeForVoting(lateStaker, 1_000 ether);

        vm.prank(address(mockGov));
        strategy.syncForVoting(lateStaker);

        assertEq(strategy.votingWeight(lateStaker), 0);
    }

    function testPostSnapshotStakeDecreaseZerosVotingWeight() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        _syncFromTracker(tracker, user);
        _advanceToEpoch(1);

        vm.prank(user);
        stVault.transfer(address(0xD00D), 1 ether);

        vm.prank(address(mockGov));
        strategy.syncForVoting(user);

        assertEq(strategy.votingWeight(user), 0);
    }

    function testNotifyVoteLocksSnapshotStakeAndCountsOncePerEpoch() public {
        address tracker = address(0xAC1);
        strategy.setActivityTracker(tracker);

        _syncFromTracker(tracker, user);
        _advanceToEpoch(1);

        vm.prank(address(mockGov));
        strategy.syncForVoting(user);

        uint256 expectedWeight = _expectedVotingWeight(user, 0, 150 * 1e8, 80 * 1e8, 1_000 * 1e8, 500 * 1e8);
        assertEq(strategy.votingWeight(user), expectedWeight);

        uint256 unlockAt = strategy.end(0) + 30 days / 4;
        vm.prank(address(mockGov));
        strategy.notifyVote(user);

        assertEq(strategy.lifetimeVotes(user), 1);
        assertEq(stVault.lockedUntil(user), unlockAt);
        assertEq(stVault.lockedBalanceOf(user), 1_000 ether);
        assertEq(strategy.votingWeight(user), expectedWeight);

        vm.prank(address(mockGov));
        strategy.notifyVote(user);
        assertEq(strategy.lifetimeVotes(user), 1);
        assertEq(stVault.lockedBalanceOf(user), 1_000 ether);
        assertEq(strategy.votingWeight(user), expectedWeight);

        vm.prank(user);
        vm.expectRevert(StKSKDVault.Locked.selector);
        stVault.unstake(1 ether);

        vm.warp(unlockAt);
        assertEq(stVault.lockedBalanceOf(user), 0);
    }
}

contract MockGovernorStrategy {
    mapping(uint256 => bool) public finalized;
    uint256 public epochValue;

    function setFinalized(uint256 epoch, bool status) external {
        finalized[epoch] = status;
    }

    function setEpoch(uint256 epoch) external {
        epochValue = epoch;
    }

    function currentEpoch() external view returns (uint256) {
        return epochValue;
    }

    function epochFinalized(uint256 epoch) external view returns (bool) {
        return finalized[epoch];
    }
}

contract ToggleAaveOracle is IAaveOracle {
    error ToggleAaveOracleUnavailable();

    mapping(address => uint256) public prices;
    IPoolAddressesProvider public provider;
    bool public shouldRevert;

    constructor(IPoolAddressesProvider provider_) {
        provider = provider_;
    }

    function setAssetPrice(address asset, uint256 price) external {
        prices[asset] = price;
    }

    function setShouldRevert(bool value) external {
        shouldRevert = value;
    }

    function getAssetPrice(address asset) external view returns (uint256) {
        if (shouldRevert) revert ToggleAaveOracleUnavailable();
        return prices[asset];
    }

    function getAssetsPrices(address[] calldata assets) external view returns (uint256[] memory) {
        if (shouldRevert) revert ToggleAaveOracleUnavailable();
        uint256[] memory out = new uint256[](assets.length);
        for (uint256 i; i < assets.length; ++i) {
            out[i] = prices[assets[i]];
        }
        return out;
    }

    function BASE_CURRENCY() external pure returns (address) {
        return address(0);
    }

    function BASE_CURRENCY_UNIT() external pure returns (uint256) {
        return 1e8;
    }

    function ADDRESSES_PROVIDER() external view returns (IPoolAddressesProvider) {
        return provider;
    }

    function getSourceOfAsset(address) external pure returns (address) {
        return address(0);
    }

    function setAssetSources(address[] calldata, address[] calldata) external {}

    function setFallbackOracle(address) external {}

    function getFallbackOracle() external pure returns (address) {
        return address(0);
    }
}

contract ToggleDataProvider {
    error ToggleDataProviderUnavailable();

    struct ReserveTokens {
        address aToken;
        address vToken;
    }

    mapping(address => ReserveTokens) public tokens;
    bool public shouldRevert;

    function setReserveTokens(address reserve, address aToken, address vToken) external {
        tokens[reserve] = ReserveTokens({aToken: aToken, vToken: vToken});
    }

    function setShouldRevert(bool value) external {
        shouldRevert = value;
    }

    function getReserveTokensAddresses(address reserve)
        external
        view
        returns (address aToken, address stableDebtToken, address variableDebtToken)
    {
        if (shouldRevert) revert ToggleDataProviderUnavailable();
        ReserveTokens memory reserveTokens = tokens[reserve];
        return (reserveTokens.aToken, address(0), reserveTokens.vToken);
    }
}

contract BlockingSentinel {
    function isBorrowAllowed() external pure returns (bool) {
        return false;
    }
}
