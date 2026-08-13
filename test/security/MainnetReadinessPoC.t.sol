// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {ITransferStrategyBase} from "@aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {AggregatorInterface} from "@aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";
import {KSKD} from "../../src/KSKD.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {KaskadStrategy} from "../../src/dao/KaskadStrategy.sol";
import {KaskadGovernor} from "../../src/dao/KaskadGovernor.sol";
import {KSKDEmissionVault} from "../../src/dao/KSKDEmissionVault.sol";
import {EmissionManager} from "../../src/dao/EmissionManager.sol";
import {StKSKDVault} from "../../src/pools/StKSKDVault.sol";
import {ERC20Mintable} from "../mocks/ERC20Mintable.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {BaseTest, MockScaledToken} from "../BaseTest.t.sol";

contract MainnetReadinessPoCTest is BaseTest, DecisionParams {
    uint256 internal constant EPOCH_DURATION = 30 days;
    address internal constant USER = address(0xBEEF);
    address internal constant PASSIVE_STAKER = address(0xCAFE);
    address internal constant REWARDS_CONTROLLER = address(0xA11CE);

    uint256[] internal distributedEpochs;

    function testSentinelDownDoesNotBlockRewardsHandleAction() public {
        KSKD kskd = new KSKD(address(this));
        ERC20Mintable basket = new ERC20Mintable("Basket", "BASK", 18);
        MockScaledToken aToken = new MockScaledToken("aToken", "aT", 18);
        MockScaledToken vToken = new MockScaledToken("vToken", "vT", 18);
        addReserve(address(token18), address(aToken), address(vToken), 1e8);

        aToken.mint(USER, 100 ether);
        aToken.mint(address(0xDEAD), 900 ether);
        vToken.mint(address(0xDEAD), 500 ether);
        pool.setAccountData(USER, 150 * 1e8, 80 * 1e8, 2000);

        KaskadStrategy strategy =
            new KaskadStrategy(basket, kskd, provider, address(this), block.timestamp, EPOCH_DURATION);
        KaskadGovernor governor = new KaskadGovernor(strategy, address(this), block.timestamp, EPOCH_DURATION);
        strategy.initialize(governor, address(0xBEEF));

        KaskadRewardsController rewards = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            EPOCH_DURATION,
            address(this),
            address(this)
        );
        KaskadActivityTracker tracker =
            new KaskadActivityTracker(strategy, rewards, block.timestamp, EPOCH_DURATION, address(this));
        strategy.setActivityTracker(address(tracker));
        rewards.initialize(address(tracker));

        provider.setPriceOracleSentinel(address(new PocBlockingSentinel()));

        uint256 totalSupply = aToken.totalSupply();
        uint256 userBalance = aToken.balanceOf(USER);

        vm.prank(address(aToken));
        rewards.handleAction(USER, totalSupply, userBalance);
    }

    function testStakeOnlyAccountCannotVoteWithoutProtocolPosition() public {
        KSKD kskd = new KSKD(address(this));
        StKSKDVault stVault = new StKSKDVault(kskd, "Staked KSKD", "stKSKD", address(this));
        ERC20Mintable basket = new ERC20Mintable("Basket", "BASK", 18);
        KaskadStrategy strategy =
            new KaskadStrategy(basket, kskd, provider, address(this), block.timestamp, EPOCH_DURATION);
        KaskadGovernor governor = new KaskadGovernor(strategy, address(this), block.timestamp, EPOCH_DURATION);
        strategy.initialize(governor, address(stVault));

        kskd.transfer(PASSIVE_STAKER, 1_000 ether);
        vm.startPrank(PASSIVE_STAKER);
        kskd.approve(address(stVault), 1_000 ether);
        stVault.stake(1_000 ether);
        vm.stopPrank();

        vm.warp(block.timestamp + EPOCH_DURATION + 1);

        (uint256 passiveCollateral,,) = pool.accountData(PASSIVE_STAKER);
        assertEq(passiveCollateral, 0);
        assertEq(strategy.votingWeight(PASSIVE_STAKER), 0);

        vm.prank(PASSIVE_STAKER);
        vm.expectRevert(KaskadGovernor.ZeroWeight.selector);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);

        assertFalse(governor.hasVoted(0, PASSIVE_STAKER, Decision.TVL_MIN_SUPPLY_USD));

        vm.prank(PASSIVE_STAKER);
        stVault.unstake(1_000 ether);
        assertEq(kskd.balanceOf(PASSIVE_STAKER), 1_000 ether);
    }

    function testRemovedEmissionAssetIsZeroedWhenAssetSetChanges() public {
        KSKDEmissionVault vault = new KSKDEmissionVault(block.timestamp, EPOCH_DURATION);
        KSKD kskd = new KSKD(address(vault));
        PocEmissionStrategy strategy = new PocEmissionStrategy();
        PocRewardsController rewards = new PocRewardsController();
        EmissionManager manager = new EmissionManager(
            address(this), vault, address(strategy), address(kskd), block.timestamp, EPOCH_DURATION
        );
        vault.initialize(IERC20(address(kskd)), address(manager));
        manager.initialize(address(rewards));

        address oldAsset = address(0xA1);
        address newAsset = address(0xA2);
        address[] memory firstSupplierAssets = new address[](1);
        firstSupplierAssets[0] = oldAsset;
        manager.configureAssets(firstSupplierAssets, new address[](0));
        uint256 oldRate = rewards.emissionPerSecond(oldAsset);
        uint256 expectedRate = vault.epochEmission(0) / EPOCH_DURATION;
        assertEq(oldRate, expectedRate);

        address[] memory secondSupplierAssets = new address[](1);
        secondSupplierAssets[0] = newAsset;
        manager.configureAssets(secondSupplierAssets, new address[](0));

        assertEq(rewards.emissionPerSecond(oldAsset), 0);
        assertEq(rewards.emissionPerSecond(newAsset), expectedRate);
    }

    function testFinalizeEpochDoesNotDistributeUntilRewardsControllerTriggers() public {
        PocGovernorStrategy strategy = new PocGovernorStrategy();
        KaskadGovernor governor = new KaskadGovernor(strategy, address(this), block.timestamp, EPOCH_DURATION);
        KSKDEmissionVault vault = new KSKDEmissionVault(block.timestamp, EPOCH_DURATION);
        KSKD kskd = new KSKD(address(vault));
        EmissionManager manager = new EmissionManager(
            address(this), vault, address(strategy), address(kskd), block.timestamp, EPOCH_DURATION
        );
        vault.initialize(IERC20(address(kskd)), address(manager));
        manager.initialize(REWARDS_CONTROLLER);
        strategy.setWeight(100);
        uint256 expectedEmission = vault.epochEmission(0);

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 100);
        vm.warp(block.timestamp + governor.VOTING_WINDOW() + 1);
        governor.finalizeEpoch(0);

        assertTrue(governor.epochFinalized(0));
        assertFalse(vault.epochClaimed(0));
        assertEq(kskd.balanceOf(REWARDS_CONTROLLER), 0);

        vm.prank(REWARDS_CONTROLLER);
        assertTrue(manager.maybeDistributeEpoch(0));
        assertTrue(vault.epochClaimed(0));
        assertEq(kskd.balanceOf(REWARDS_CONTROLLER), expectedEmission);

        vm.prank(REWARDS_CONTROLLER);
        assertFalse(manager.maybeDistributeEpoch(0));
        assertEq(kskd.balanceOf(REWARDS_CONTROLLER), expectedEmission);

        vm.prank(address(0xDEAD));
        vm.expectRevert(EmissionManager.UnauthorizedCaller.selector);
        manager.maybeDistributeEpoch(0);
    }

    function testPocGovernanceCanLowerSupplierMinimumBelowDocumentedFloor() public {
        PocGovernorStrategy strategy = new PocGovernorStrategy();
        KaskadGovernor governor = new KaskadGovernor(strategy, address(this), block.timestamp, EPOCH_DURATION);
        strategy.setWeight(100);

        vm.warp(block.timestamp + EPOCH_DURATION + 1);
        governor.vote(Decision.TVL_MIN_SUPPLY_USD, 85);
        vm.warp(block.timestamp + governor.VOTING_WINDOW() + 1);
        governor.finalizeEpoch(0);

        assertEq(strategy.supplierDepositMinUsd(), 85 * 1e8);
    }

    function testRewardsSyncEpochsIsBoundedAndCanCatchUpInBatches() public {
        KSKD kskd = new KSKD(address(this));
        KaskadRewardsController rewards = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(new PocRewardsStrategy()),
            address(kskd),
            block.timestamp,
            EPOCH_DURATION,
            address(this),
            address(this)
        );
        rewards.initialize(address(this));

        vm.warp(block.timestamp + (50 * EPOCH_DURATION) + 1);
        uint256 processed = rewards.syncEpochs(0);

        assertEq(processed, rewards.MAX_SYNC_BATCH_SIZE());
        assertEq(distributedEpochs.length, rewards.MAX_SYNC_BATCH_SIZE());
        assertEq(rewards.nextEpochToProcess(), rewards.MAX_SYNC_BATCH_SIZE());

        processed = rewards.syncEpochs(1000);
        assertEq(processed, rewards.MAX_SYNC_BATCH_SIZE());
        assertEq(distributedEpochs.length, rewards.MAX_SYNC_BATCH_SIZE() * 2);
        assertEq(rewards.nextEpochToProcess(), rewards.MAX_SYNC_BATCH_SIZE() * 2);

        processed = rewards.syncEpochs(1000);
        assertEq(processed, 2);
        assertEq(distributedEpochs.length, 50);
        assertEq(rewards.nextEpochToProcess(), 50);

        for (uint256 i; i < distributedEpochs.length; ++i) {
            assertEq(distributedEpochs[i], i);
        }
    }

    function maybeDistributeEpoch(uint256 epoch) external returns (bool) {
        distributedEpochs.push(epoch);
        return true;
    }

    function updateEmissionWithRollover(uint256, uint256) external {}

    function snapshotPreviousEpochs() external {}

    function closeUserEpochs(address[] calldata, address) external {}
}

contract PocBlockingSentinel {
    function isBorrowAllowed() external pure returns (bool) {
        return false;
    }
}

contract PocRewardsController {
    mapping(address => uint256) internal rates;

    function configureAssets(RewardsDataTypes.RewardsConfigInput[] memory config) external {
        for (uint256 i; i < config.length; ++i) {
            rates[config[i].asset] = config[i].emissionPerSecond;
        }
    }

    function setEmissionPerSecond(address asset, address[] calldata, uint88[] calldata newEmissionsPerSecond) external {
        rates[asset] = newEmissionsPerSecond[0];
    }

    function emissionPerSecond(address asset) external view returns (uint256) {
        return rates[asset];
    }
}

contract PocEmissionStrategy {
    uint16 public emissionSplitBps = 10_000;
}

contract PocRewardsStrategy {
    function undistributedToNextEpochBps() external pure returns (uint16) {
        return 10_000;
    }
}

contract PocGovernorStrategy is IKaskadStrategy {
    uint256 internal weight;
    uint16 public override supplierUptimeThresholdBps = 9000;
    uint16 public borrowerLtvThresholdBps = 1500;
    uint16 public override borrowerUptimeThresholdBps = 5500;
    uint256 public override supplierDepositMinUsd = 100e8;
    uint256 public override cachedTVL;
    uint16 public override emissionSplitBps = 5000;
    uint16 public override cashflowToVotersBpsGov = 5000;
    uint16 public override supplyAdjustmentShareBpsGov = 1500;
    uint16 public override coreFundingShareBpsGov = 500;
    uint16 public override milestoneTvlVsVestedBps = 5000;
    uint16 public override undistributedToNextEpochBps = 5000;
    mapping(address => uint256) public votes;

    function setWeight(uint256 weight_) external {
        weight = weight_;
    }

    function applyDecision(DecisionParams.Decision decision, uint16 value) external {
        if (decision == DecisionParams.Decision.TVL_MIN_SUPPLY_USD) {
            supplierDepositMinUsd = uint256(value) * 1e8;
        } else if (decision == DecisionParams.Decision.TVL_MIN_SUPPLY_UPTIME_BPS) {
            supplierUptimeThresholdBps = value;
        } else if (decision == DecisionParams.Decision.BORROWER_MIN_LTV_BPS) {
            borrowerLtvThresholdBps = value;
        } else if (decision == DecisionParams.Decision.BORROWER_MIN_UPTIME_BPS) {
            borrowerUptimeThresholdBps = value;
        } else if (decision == DecisionParams.Decision.EMISSION_SUPPLIERS_SHARE_BPS) {
            emissionSplitBps = value;
        } else if (decision == DecisionParams.Decision.UNDISTRIBUTED_TO_NEXT_EPOCH_BPS) {
            undistributedToNextEpochBps = value;
        } else if (decision == DecisionParams.Decision.DAO_TVL_INCENTIVES_SHARE_BPS) {
            cashflowToVotersBpsGov = value;
        } else if (decision == DecisionParams.Decision.DAO_BURN_SHARE_BPS) {
            supplyAdjustmentShareBpsGov = value;
        } else if (decision == DecisionParams.Decision.DAO_KASPA_CORE_SHARE_BPS) {
            coreFundingShareBpsGov = value;
        } else if (decision == DecisionParams.Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS) {
            milestoneTvlVsVestedBps = value;
        }
    }

    function syncParticipation(address) external {}

    function syncForVoting(address) external {}

    function notifyVote(address account) external {
        votes[account]++;
    }

    function resetSupplierEligibility(address) external {}

    function resetBorrowerEligibility(address) external {}

    function setActivityTracker(address) external {}

    function votingWeight(address) external view returns (uint256) {
        return weight;
    }

    function isEligibleSupplier(address, uint256) external pure returns (bool) {
        return false;
    }

    function isEligibleBorrower(address, uint256) external pure returns (bool) {
        return false;
    }

    function getProtocolTVL() external pure returns (uint256) {
        return 0;
    }

    function userEpochState(address)
        external
        pure
        returns (uint256, uint256, uint256, uint64, uint64, uint64, bool, bool)
    {
        return (0, 0, 0, 0, 0, 0, false, false);
    }
}
