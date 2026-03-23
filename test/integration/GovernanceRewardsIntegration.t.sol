// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {
    RewardsDataTypes
} from "../../lib/aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {
    ITransferStrategyBase
} from "../../lib/aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {
    AggregatorInterface
} from "../../lib/aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";
import {
    IPoolAddressesProvider
} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {KSKD} from "../../src/KSKD.sol";
import {KaskadGovernor} from "../../src/dao/KaskadGovernor.sol";
import {KaskadStrategy} from "../../src/dao/KaskadStrategy.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {KaskadActivityTracker} from "../../src/dao/KaskadActivityTracker.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";
import {SupplyAdjustment} from "../../src/utils/SupplyAdjustment.sol";
import {MockScaledToken, BaseTest} from "../BaseTest.t.sol";

contract StrategyWithCustomWeight is KaskadStrategy {
    mapping(address => uint256) internal customWeight;

    constructor(
        IERC20 basketToken_,
        KSKD kskd_,
        IPoolAddressesProvider provider_,
        address admin_,
        uint256 epochStartTimestamp
    )
        KaskadStrategy(
            basketToken_,
            kskd_,
            provider_,
            admin_,
            epochStartTimestamp
        )
    {}

    function setVotingWeightFor(
        address account,
        uint256 weight
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        customWeight[account] = weight;
    }

    function votingWeight(
        address account
    ) external view override returns (uint256) {
        return customWeight[account];
    }
}

contract GovernanceRewardsIntegrationTest is BaseTest {
    address internal user1 = address(0x100);
    address internal user2 = address(0x200);

    KSKD internal kskd;
    StrategyWithCustomWeight internal strategy;
    KaskadGovernor internal governor;
    KaskadRewardsController internal rewards;
    KaskadActivityTracker internal tracker;
    MockScaledToken internal aToken;
    MockScaledToken internal vToken;

    /// @dev Mock EmissionManager function for testing
    function maybeDistributeEpoch(uint256) external returns (bool) {
        return false;
    }

    /// @dev Mock EmissionManager function for rollover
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

        kskd = new KSKD(
            "Kaskad",
            "KSKD",
            address(this),
            address(this),
            address(this),
            address(this)
        );
        strategy = new StrategyWithCustomWeight(
            token18,
            kskd,
            provider,
            address(this),
            block.timestamp
        );
        governor = new KaskadGovernor(strategy, address(this), block.timestamp);

        rewards = new KaskadRewardsController(
            address(this),
            address(oracle),
            address(strategy),
            address(kskd),
            block.timestamp,
            address(this)
        );

        strategy.initialize(governor, address(0xBEEF));

        tracker = new KaskadActivityTracker(strategy, rewards, block.timestamp);
        strategy.setActivityTracker(address(tracker));
        rewards.initialize(address(tracker));

        _configureRewards();
    }

    function _configureRewards() internal {
        RewardsDataTypes.RewardsConfigInput[]
            memory config = new RewardsDataTypes.RewardsConfigInput[](1);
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

        // Bounds are set from constructor (85-115 for TVL_MIN_SUPPLY_USD)

        uint256 epochEnd = strategy.end(0);
        vm.warp(epochEnd + 1);

        vm.prank(user1);
        governor.vote(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 90);
        vm.prank(user2);
        governor.vote(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 110);

        vm.warp(epochEnd + 8 days);
        uint16[10] memory results = governor.finalizeEpoch(0);

        assertEq(results[0], 106);
        assertEq(
            governor.epochDecision(
                0,
                DecisionParams.Decision.TVL_MIN_SUPPLY_USD
            ),
            106
        );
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
        // Bounds are set from constructor (85-115 for TVL_MIN_SUPPLY_USD)

        vm.warp(epochEnd + 1);
        vm.prank(user1);
        governor.vote(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 85);
        vm.prank(user2);
        governor.vote(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 85);

        vm.warp(epochEnd + 8 days);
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

        (
            uint256 epochId,
            ,
            ,
            uint64 supplierEligibleSince,
            ,
            ,
            bool supplierEligible,

        ) = strategy.userEpochState(user1);
        assertEq(epochId, 2);
        assertTrue(supplierEligible);
        // With new timestamp-based eligibility, check eligibleSince is set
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

        // Transfer enough KSKD to cover potential rewards
        kskd.transfer(address(rewards), 1_000_000 ether);

        vm.prank(user1);
        uint256 claimed1 = rewards.claimRewardsToSelf(
            assets,
            type(uint256).max,
            address(kskd)
        );
        vm.prank(user2);
        uint256 claimed2 = rewards.claimRewardsToSelf(
            assets,
            type(uint256).max,
            address(kskd)
        );

        assertGt(claimed1, 0);
        assertEq(claimed2, 0);
        assertEq(kskd.balanceOf(user1), claimed1);
        assertEq(kskd.balanceOf(user2), 0);
        assertGt(rewards.getUndistributed(1, address(kskd)), 0);
    }
}
