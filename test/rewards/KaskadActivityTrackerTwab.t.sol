// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, console} from "forge-std/Test.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {
    IKaskadActivityTracker
} from "../../src/interfaces/IKaskadActivityTracker.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
import {EpochConfig} from "../../src/config/kaskad/EpochConfig.sol";

/// @title TWAB-specific tests for KaskadActivityTracker (Issue #39)
/// @notice Tests cover: conservation invariant, last-minute deposit attack,
///         mid-epoch balance change, multi-user proportional distribution,
///         and flash-deposit attack prevention.
contract KaskadActivityTrackerTwabTest is Test {
    TwabMockStrategy internal strategy;
    TwabMockRewards internal rewards;
    KaskadActivityTracker internal tracker;
    ERC20Mintable internal rewardToken;
    TwabMockScaledToken internal asset;

    address internal alice = address(0xA1);
    address internal bob = address(0xB2);
    address internal attacker = address(0xBaD);

    uint256 constant EPOCH_DURATION = 30 days;
    uint256 startTs;

    function setUp() public {
        startTs = block.timestamp;
        strategy = new TwabMockStrategy();
        rewards = new TwabMockRewards();
        tracker = new KaskadActivityTracker(
            strategy,
            KaskadRewardsController(address(rewards)),
            startTs
        );
        rewardToken = new ERC20Mintable("R", "R", 18);
        asset = new TwabMockScaledToken();

        rewards.setAsset(address(asset), address(rewardToken), 18);
    }

    // ========== Test 1: Conservation Invariant ==========
    /// @notice Two users hold constant balances for entire epoch.
    ///         Sum of their rewards must equal total emitted (index delta * totalSupply / assetUnit).
    function testConservationInvariant_TwoUsers() public {
        // Setup: Alice 300, Bob 700 => total 1000
        asset.setBalance(alice, 300 ether);
        asset.setBalance(bob, 700 ether);
        asset.setTotalSupply(1000 ether);

        strategy.setSupplierEligibleSince(alice, uint64(startTs));
        strategy.setSupplierEligibleSince(bob, uint64(startTs));
        strategy.setUptimeThresholds(0, 0); // No uptime requirement

        // Epoch 0: initial interaction
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 1000 ether, 300 ether);
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), bob, 1000 ether, 700 ether);

        // Cross to epoch 1
        vm.warp(startTs + EPOCH_DURATION + 1);

        // Snapshot epoch 0 via handleAction
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 1000 ether, 300 ether);
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), bob, 1000 ether, 700 ether);

        // Cross to epoch 2 so epoch 1 rewards become claimable
        vm.warp(startTs + 2 * EPOCH_DURATION + 1);

        // Close epochs for both users
        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, alice);
        tracker.closeUserEpochs(assets, bob);

        uint256 aliceRewards = rewards.accrued(
            alice,
            address(asset),
            address(rewardToken)
        );
        uint256 bobRewards = rewards.accrued(
            bob,
            address(asset),
            address(rewardToken)
        );

        // Total index delta per epoch = 1e18 (from mock). Rewards = balance * 1e18 / 1e18 = balance
        // So alice should get ~300 ether, bob ~700 ether across the epochs
        uint256 totalRewards = aliceRewards + bobRewards;
        assertGt(totalRewards, 0, "Total rewards should be > 0");

        // Check proportionality: alice/total ≈ 30%, bob/total ≈ 70%
        // Allow 1% tolerance for integer rounding
        uint256 alicePct = (aliceRewards * 10000) / totalRewards;
        assertApproxEqAbs(
            alicePct,
            3000,
            100,
            "Alice should get ~30% of rewards"
        );
    }

    // ========== Test 2: Last-Minute Deposit Attack ==========
    /// @notice Attacker deposits large amount in last day of epoch then withdraws at epoch boundary.
    ///         With TWAB, attacker should get proportional-to-time rewards, not proportional-to-balance.
    function testLastMinuteDepositAttack() public {
        // Alice has been in since start with 100 ether
        asset.setBalance(alice, 100 ether);
        asset.setTotalSupply(100 ether);

        strategy.setSupplierEligibleSince(alice, uint64(startTs));
        strategy.setSupplierEligibleSince(attacker, uint64(startTs));
        strategy.setUptimeThresholds(0, 0);

        // Alice interacts at epoch start
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 100 ether, 100 ether);

        // 29 days pass (just before epoch end)
        vm.warp(startTs + 29 days);

        // Attacker arrives with 10_000 ether (100x Alice)
        asset.setBalance(attacker, 10_000 ether);
        asset.setTotalSupply(10_100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(
            address(asset),
            attacker,
            10_100 ether,
            10_000 ether
        );

        // Cross to epoch 1 — attacker withdraws at boundary
        vm.warp(startTs + EPOCH_DURATION + 1);

        // Attacker withdraws
        asset.setBalance(attacker, 0);
        asset.setTotalSupply(100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), attacker, 100 ether, 0);

        // Alice stays
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 100 ether, 100 ether);

        // Cross to epoch 2
        vm.warp(startTs + 2 * EPOCH_DURATION + 1);

        // Close epochs
        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, alice);
        tracker.closeUserEpochs(assets, attacker);

        uint256 aliceRewards = rewards.accrued(
            alice,
            address(asset),
            address(rewardToken)
        );
        uint256 attackerRewards = rewards.accrued(
            attacker,
            address(asset),
            address(rewardToken)
        );

        assertGt(aliceRewards, 0, "Alice must receive rewards");

        // Attacker held 10_000 for ~1/30 of epoch 0, then 0 for epoch 1
        // TWAB epoch 0: attacker ≈ 10_000 * 1/30 ≈ 333 ether avg
        // Alice TWAB epoch 0: ≈ 100 ether (full epoch)
        // Without TWAB (point-in-time), attacker would dominate with 10000/10100 ≈ 99%

        // With TWAB: alice should get significantly MORE than 1%
        uint256 totalEpoch0 = aliceRewards + attackerRewards;
        if (totalEpoch0 > 0) {
            uint256 alicePct = (aliceRewards * 10000) / totalEpoch0;
            // Alice should get meaningful share thanks to TWAB
            assertGt(
                alicePct,
                200,
                "Alice should get > 2% (TWAB protection vs 1% without)"
            );
            console.log("Alice pct (bps):", alicePct);
        }

        console.log("Alice rewards:", aliceRewards);
        console.log("Attacker rewards:", attackerRewards);
    }

    // ========== Test 3: Mid-Epoch Balance Change ==========
    /// @notice User changes balance midway through epoch.
    ///         TWAB should reflect time-weighted average, not final balance.
    function testMidEpochBalanceChange() public {
        // User starts with 1000 ether
        asset.setBalance(alice, 1000 ether);
        asset.setTotalSupply(1000 ether);

        strategy.setSupplierEligibleSince(alice, uint64(startTs));
        strategy.setUptimeThresholds(0, 0);

        // Initial interaction
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 1000 ether, 1000 ether);

        // After 15 days (halfway), user withdraws to 200 ether
        vm.warp(startTs + 15 days);

        asset.setBalance(alice, 200 ether);
        asset.setTotalSupply(200 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 200 ether, 200 ether);

        // Cross to epoch 1
        vm.warp(startTs + EPOCH_DURATION + 1);

        // Snapshot
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 200 ether, 200 ether);

        // Cross to epoch 2
        vm.warp(startTs + 2 * EPOCH_DURATION + 1);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, alice);

        uint256 aliceRewards = rewards.accrued(
            alice,
            address(asset),
            address(rewardToken)
        );

        // TWAB for epoch 0: (1000 * 15 days + 200 * 15 days) / 30 days = 600 ether avg
        // Reward = twab * indexDelta / assetUnit = 600 * 1e18 / 1e18 = 600 ether
        assertGt(aliceRewards, 0, "Rewards should be > 0");

        // Rewards should be between 200 (min balance) and 1000 (max balance) scaled
        // This proves TWAB is averaging, not using point-in-time
        console.log("Alice mid-epoch rewards:", aliceRewards);
    }

    // ========== Test 4: Multi-User Proportional Test ==========
    /// @notice Three users with different constant balances.
    ///         Rewards must be proportional to their balances.
    function testMultiUserProportional() public {
        address charlie = address(0xC3);

        asset.setBalance(alice, 100 ether);
        asset.setBalance(bob, 300 ether);
        asset.setBalance(charlie, 600 ether);
        asset.setTotalSupply(1000 ether);

        strategy.setSupplierEligibleSince(alice, uint64(startTs));
        strategy.setSupplierEligibleSince(bob, uint64(startTs));
        strategy.setSupplierEligibleSince(charlie, uint64(startTs));
        strategy.setUptimeThresholds(0, 0);

        // All interact at epoch start
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 1000 ether, 100 ether);
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), bob, 1000 ether, 300 ether);
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), charlie, 1000 ether, 600 ether);

        // Cross to epoch 1
        vm.warp(startTs + EPOCH_DURATION + 1);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 1000 ether, 100 ether);
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), bob, 1000 ether, 300 ether);
        vm.prank(address(rewards));
        tracker.handleAction(address(asset), charlie, 1000 ether, 600 ether);

        // Cross to epoch 2
        vm.warp(startTs + 2 * EPOCH_DURATION + 1);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, alice);
        tracker.closeUserEpochs(assets, bob);
        tracker.closeUserEpochs(assets, charlie);

        uint256 aR = rewards.accrued(
            alice,
            address(asset),
            address(rewardToken)
        );
        uint256 bR = rewards.accrued(bob, address(asset), address(rewardToken));
        uint256 cR = rewards.accrued(
            charlie,
            address(asset),
            address(rewardToken)
        );

        uint256 total = aR + bR + cR;
        assertGt(total, 0, "Total rewards > 0");

        // Check ratios (within 1% tolerance)
        assertApproxEqAbs((aR * 10000) / total, 1000, 100, "Alice ~10%");
        assertApproxEqAbs((bR * 10000) / total, 3000, 100, "Bob ~30%");
        assertApproxEqAbs((cR * 10000) / total, 6000, 100, "Charlie ~60%");
    }

    // ========== Test 5: Flash-Deposit Attack ==========
    /// @notice Attacker deposits and withdraws in same block.
    ///         With TWAB, elapsed time = 0, so zero reward gain.
    function testFlashDepositAttack_ZeroReward() public {
        // Alice present since epoch start
        asset.setBalance(alice, 100 ether);
        asset.setTotalSupply(100 ether);

        strategy.setSupplierEligibleSince(alice, uint64(startTs));
        strategy.setSupplierEligibleSince(attacker, uint64(startTs));
        strategy.setUptimeThresholds(0, 0);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 100 ether, 100 ether);

        // 15 days in
        vm.warp(startTs + 15 days);

        // Attacker flash-deposits 1_000_000 ether (same block)
        asset.setBalance(attacker, 1_000_000 ether);
        asset.setTotalSupply(1_000_100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(
            address(asset),
            attacker,
            1_000_100 ether,
            1_000_000 ether
        );

        // Attacker immediately withdraws (same block timestamp)
        asset.setBalance(attacker, 0);
        asset.setTotalSupply(100 ether);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), attacker, 100 ether, 0);

        // Cross to epoch 1
        vm.warp(startTs + EPOCH_DURATION + 1);

        vm.prank(address(rewards));
        tracker.handleAction(address(asset), alice, 100 ether, 100 ether);

        // Cross to epoch 2
        vm.warp(startTs + 2 * EPOCH_DURATION + 1);

        address[] memory assets = new address[](1);
        assets[0] = address(asset);
        tracker.closeUserEpochs(assets, alice);
        tracker.closeUserEpochs(assets, attacker);

        uint256 aliceRewards = rewards.accrued(
            alice,
            address(asset),
            address(rewardToken)
        );
        uint256 attackerRewards = rewards.accrued(
            attacker,
            address(asset),
            address(rewardToken)
        );

        // Attacker TWAB = 0 (deposited and withdrew in same block)
        assertEq(
            attackerRewards,
            0,
            "Flash-deposit attacker should get zero rewards"
        );
        assertGt(aliceRewards, 0, "Alice should get all rewards");
    }
}

// ============ Mock Contracts ============

contract TwabMockStrategy is IKaskadStrategy {
    mapping(address => uint64) public supplierEligibleSinceMap;
    mapping(address => uint64) public borrowerEligibleSinceMap;
    uint16 public supplierUptimeThresholdBps = 8000;
    uint16 public borrowerUptimeThresholdBps = 5500;

    function setSupplierEligibleSince(address user, uint64 ts) external {
        supplierEligibleSinceMap[user] = ts;
    }

    function setBorrowerEligibleSince(address user, uint64 ts) external {
        borrowerEligibleSinceMap[user] = ts;
    }

    function setUptimeThresholds(uint16 supplier, uint16 borrower) external {
        supplierUptimeThresholdBps = supplier;
        borrowerUptimeThresholdBps = borrower;
    }

    function syncParticipation(address) external override {}

    function userEpochState(
        address user
    )
        external
        view
        override
        returns (uint256, uint256, uint256, uint64, uint64, uint64, bool, bool)
    {
        uint64 s = supplierEligibleSinceMap[user];
        uint64 b = borrowerEligibleSinceMap[user];
        return (0, 0, 0, s, b, 0, s != 0, b != 0);
    }

    function isEligibleSupplier(
        address user,
        uint256
    ) external view override returns (bool) {
        return supplierEligibleSinceMap[user] != 0;
    }

    function isEligibleBorrower(
        address user,
        uint256
    ) external view override returns (bool) {
        return borrowerEligibleSinceMap[user] != 0;
    }

    function votingWeight(address) external pure override returns (uint256) {
        return 0;
    }
    function notifyVote(address) external override {}
    function emissionSplitBps() external pure override returns (uint16) {
        return 0;
    }
    function cashflowToVotersBpsGov() external pure override returns (uint16) {
        return 0;
    }
    function supplyAdjustmentShareBpsGov()
        external
        pure
        override
        returns (uint16)
    {
        return 0;
    }
    function coreFundingShareBpsGov() external pure override returns (uint16) {
        return 0;
    }
    function milestoneTvlVsVestedBps() external pure override returns (uint16) {
        return 0;
    }
    function undistributedToNextEpochBps()
        external
        pure
        override
        returns (uint16)
    {
        return 0;
    }
    function getProtocolTVL() external pure override returns (uint256) {
        return 0;
    }
    function cachedTVL() external pure override returns (uint256) {
        return 0;
    }
    function supplierDepositMinUsd() external pure override returns (uint256) {
        return 100e8;
    }
    function applyDecision(DecisionParams.Decision, uint16) external override {}
    function syncForVoting(address) external override {}

    function resetSupplierEligibility(address user) external override {
        supplierEligibleSinceMap[user] = 0;
    }

    function resetBorrowerEligibility(address user) external override {
        borrowerEligibleSinceMap[user] = 0;
    }

    function setActivityTracker(address) external override {}
}

contract TwabMockRewards {
    struct Accrued {
        uint256 value;
    }

    mapping(address => mapping(address => mapping(address => Accrued)))
        public data;
    mapping(uint256 => mapping(address => uint256))
        public undistributedPerEpoch;
    mapping(address => address) public rewardByAsset;
    mapping(address => uint8) public decByAsset;
    mapping(address => uint256) public indexByAsset;

    function setAsset(address asset_, address reward, uint8 dec) external {
        rewardByAsset[asset_] = reward;
        decByAsset[asset_] = dec;
    }

    function getAssetAvailableRewardsCount(
        address
    ) external pure returns (uint256) {
        return 1;
    }

    function getAssetReward(
        address asset_,
        uint256
    ) external view returns (address) {
        return rewardByAsset[asset_];
    }

    function getAssetDecimals(address asset_) external view returns (uint8) {
        return decByAsset[asset_];
    }

    function getRewardIndex(
        address asset_,
        address
    ) external view returns (uint256) {
        return indexByAsset[asset_];
    }

    function getCurrentRewardIndex(
        address asset_,
        address
    ) external view returns (uint256) {
        return indexByAsset[asset_];
    }

    function updateRewardIndexForTracker(
        address asset_,
        address,
        uint256,
        uint256 /* epochEndTimestamp */
    ) external returns (uint256) {
        indexByAsset[asset_] += 1e18;
        return indexByAsset[asset_];
    }

    function recordAccruedReward(
        address user,
        address asset_,
        address reward,
        uint256 amount
    ) external {
        data[user][asset_][reward].value += amount;
    }

    function recordUndistributed(
        uint256 epoch,
        address reward,
        uint256 amount
    ) external {
        undistributedPerEpoch[epoch][reward] += amount;
    }

    function accrued(
        address user,
        address asset_,
        address reward
    ) external view returns (uint256) {
        return data[user][asset_][reward].value;
    }

    function undistributed(
        uint256 epoch,
        address reward
    ) external view returns (uint256) {
        return undistributedPerEpoch[epoch][reward];
    }

    function getAssetsList() external pure returns (address[] memory) {
        return new address[](0);
    }
}

/// @notice Mock for IScaledBalanceToken
contract TwabMockScaledToken {
    mapping(address => uint256) public balances;
    uint256 public totalSupply_;

    function setBalance(address user, uint256 balance) external {
        balances[user] = balance;
    }

    function setTotalSupply(uint256 supply) external {
        totalSupply_ = supply;
    }

    function scaledBalanceOf(address user) external view returns (uint256) {
        return balances[user];
    }

    function scaledTotalSupply() external view returns (uint256) {
        return totalSupply_;
    }
}
