// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {KaskadRewardsController} from "../../src/KaskadRewardsController.sol";
import {KaskadStrategy} from "../../src/dao/KaskadStrategy.sol";
import {IKaskadStrategy} from "../../src/interfaces/IKaskadStrategy.sol";
import {
    RewardsDataTypes
} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {
    IScaledBalanceToken
} from "@aave-v3-origin/src/contracts/interfaces/IScaledBalanceToken.sol";
import {
    IERC20Detailed
} from "@aave-v3-origin/src/contracts/dependencies/openzeppelin/contracts/IERC20Detailed.sol";
import {
    IPoolAddressesProvider
} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {
    IAaveOracle
} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {
    DataTypes
} from "@aave-v3-origin/src/contracts/protocol/libraries/types/DataTypes.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mintable} from "../../src/mocks/ERC20Mintable.sol";
import {KSKD} from "../../src/KSKD.sol";
import {SupplyAdjustment} from "../../src/utils/SupplyAdjustment.sol";
import {KaskadGovernor} from "../../src/dao/KaskadGovernor.sol";
import {DecisionParams} from "../../src/utils/DecisionParams.sol";

contract MockScaledToken is IScaledBalanceToken {
    uint8 public immutable decimals;
    mapping(address => uint256) internal balances;
    uint256 internal supply;

    constructor(uint8 d) {
        decimals = d;
    }

    function setBalance(address user, uint256 bal, uint256 total) external {
        balances[user] = bal;
        supply = total;
    }

    function scaledBalanceOf(address user) external view returns (uint256) {
        return balances[user];
    }

    function getScaledUserBalanceAndSupply(
        address user
    ) external view returns (uint256, uint256) {
        return (balances[user], supply);
    }

    function scaledTotalSupply() external view returns (uint256) {
        return supply;
    }

    function getPreviousIndex(address) external pure returns (uint256) {
        return 0;
    }
}

contract MockActivityTracker {
    address public lastUser;
    address[] public lastAssets;
    bool public handleCalled;

    function closeUserEpochs(address[] calldata assets, address user) external {
        lastUser = user;
        lastAssets = assets;
    }

    function handleAction(address, address, uint256, uint256) external {
        handleCalled = true;
    }
}

contract MockSupplyAdjustment {
    uint256 public burned;

    function burn(uint256 amount) external {
        burned += amount;
    }
}

contract MockStrategyForRewards {
    uint16 public bps = 5000;

    function undistributedToNextEpochBps() external view returns (uint16) {
        return bps;
    }
}

contract RewardsHarness is KaskadRewardsController {
    constructor(
        address em,
        address oracle,
        address strat,
        address supply,
        uint256 epochStartTimestamp,
        address pauser
    )
        KaskadRewardsController(
            em,
            oracle,
            strat,
            supply,
            epochStartTimestamp,
            pauser
        )
    {}

    function seedAsset(
        address asset,
        address reward,
        uint8 decimals_,
        address user,
        uint256 accrued,
        uint88 emission,
        uint32 endTs
    ) external {
        RewardsDataTypes.AssetData storage a = _assets[asset];
        a.decimals = decimals_;
        a.availableRewards[0] = reward;
        a.availableRewardsCount = 1;
        a.rewards[reward].usersData[user].accrued = uint128(accrued);
        a.rewards[reward].emissionPerSecond = emission;
        a.rewards[reward].lastUpdateTimestamp = uint32(block.timestamp - 1);
        a.rewards[reward].distributionEnd = endTs;
        _rewardsList.push(reward);
        _assetsList.push(asset);
    }
}

contract MockOracle is IAaveOracle {
    mapping(address => uint256) public prices;

    function setPrice(address asset, uint256 price) external {
        prices[asset] = price;
    }

    function getAssetPrice(address asset) external view returns (uint256) {
        return prices[asset];
    }

    function ADDRESSES_PROVIDER()
        external
        pure
        returns (IPoolAddressesProvider)
    {
        return IPoolAddressesProvider(address(0));
    }

    function setAssetSources(address[] calldata, address[] calldata) external {}

    function setFallbackOracle(address) external {}

    function getAssetsPrices(
        address[] calldata assets
    ) external view returns (uint256[] memory) {
        uint256[] memory out = new uint256[](assets.length);
        for (uint256 i; i < assets.length; i++) out[i] = prices[assets[i]];
        return out;
    }

    function getSourceOfAsset(address) external pure returns (address) {
        return address(0);
    }

    function getFallbackOracle() external pure returns (address) {
        return address(0);
    }

    function BASE_CURRENCY() external pure returns (address) {
        return address(0);
    }

    function BASE_CURRENCY_UNIT() external pure returns (uint256) {
        return 1;
    }
}

contract MockGovernor {
    bool public finalized;
    uint256 public epoch;

    function setFinalized(bool v) external {
        finalized = v;
    }

    function setEpoch(uint256 e) external {
        epoch = e;
    }

    function currentEpoch() external view returns (uint256) {
        return epoch;
    }

    function epochFinalized(uint256) external view returns (bool) {
        return finalized;
    }
}

contract MockPool {
    address[] public reserves;
    uint256 public collateral;
    uint256 public debt;
    uint256 public ltv;

    function setAccountData(uint256 c, uint256 d, uint256 ltv_) external {
        collateral = c;
        debt = d;
        ltv = ltv_;
    }

    function setReserves(address[] memory r) external {
        reserves = r;
    }

    function getReservesList() external view returns (address[] memory) {
        return reserves;
    }

    function getUserAccountData(
        address
    )
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256)
    {
        return (collateral, debt, 0, 0, ltv, 0);
    }
}

contract MockDataProvider {
    struct ReserveTokens {
        address aToken;
        address debt;
    }
    mapping(address => ReserveTokens) public data;

    function setReserveTokens(
        address underlying,
        address aToken,
        address debt
    ) external {
        data[underlying] = ReserveTokens(aToken, debt);
    }

    function getReserveTokensAddresses(
        address underlying
    ) external view returns (address, address, address) {
        ReserveTokens memory r = data[underlying];
        return (r.aToken, address(0), r.debt);
    }
}

contract MockProvider is IPoolAddressesProvider {
    address public oracle;
    address public pool;
    address public dataProvider;

    constructor(address o, address p, address d) {
        oracle = o;
        pool = p;
        dataProvider = d;
    }

    function getPriceOracle() external view returns (address) {
        return oracle;
    }

    function getPoolDataProvider() external view returns (address) {
        return dataProvider;
    }

    function getPool() external view returns (address) {
        return pool;
    }

    function getACLManager() external pure returns (address) {
        return address(0);
    }

    function getACLAdmin() external pure returns (address) {
        return address(0);
    }

    function setPoolAdmin(address) external {}

    function setEmergencyAdmin(address) external {}

    function setPoolConfiguratorImpl(address) external {}

    function setPriceOracle(address) external {}

    function setPriceOracleSentinel(address) external {}

    function setPoolDataProvider(address newDataProvider) external {
        dataProvider = newDataProvider;
    }

    function setPoolImpl(address newPoolImpl) external {
        pool = newPoolImpl;
    }

    function setACLManager(address) external {}

    function setACLAdmin(address) external {}

    function setPoolPauseGuardian(address) external {}

    function registerPoolConfiguratorProxy(address) external {}

    function getPoolConfigurator() external pure returns (address) {
        return address(0);
    }

    function getPriceOracleSentinel() external pure returns (address) {
        return address(0);
    }

    function getAddress(bytes32) external pure returns (address) {
        return address(0);
    }

    function setAddress(bytes32, address) external {}

    function setAddressAsProxy(bytes32, address) external {}

    function setMarketId(string calldata) external {}

    function getMarketId() external pure returns (string memory) {
        return "";
    }

    function getPoolProxy() external pure returns (address) {
        return address(0);
    }
}

contract StrategyHarness is KaskadStrategy {
    constructor(
        IERC20 basket,
        KSKD kskd,
        IPoolAddressesProvider provider,
        address timelock,
        uint256 epochStartTimestamp
    ) KaskadStrategy(basket, kskd, provider, timelock, epochStartTimestamp) {}
}

contract RewardsControllerCoverageTest is Test {
    RewardsHarness internal controller;
    MockActivityTracker internal tracker;
    MockSupplyAdjustment internal supplyAdj;
    MockStrategyForRewards internal strategy;
    MockScaledToken internal aToken;
    ERC20Mintable internal reward;
    address internal user = address(this);

    function setUp() public {
        tracker = new MockActivityTracker();
        supplyAdj = new MockSupplyAdjustment();
        strategy = new MockStrategyForRewards();
        aToken = new MockScaledToken(6);
        reward = new ERC20Mintable("R", "R", 18);
        controller = new RewardsHarness(
            address(this),
            address(new MockOracle()),
            address(strategy),
            address(supplyAdj),
            block.timestamp,
            address(this)
        );
        controller.initialize(address(tracker));
        address asset = address(aToken);
        controller.seedAsset(
            asset,
            address(reward),
            6,
            user,
            100 ether,
            1e18,
            uint32(block.timestamp + 1000)
        );
        aToken.setBalance(user, 1e18, 2e18);
    }

    function testRecycleUndistributedSplitAndBurn() public {
        reward.mint(address(controller), 1 ether);
        vm.prank(address(tracker));
        controller.recordUndistributed(0, address(reward), 1 ether);
        vm.warp(block.timestamp + 31 days);
        controller.recycleUndistributed(0, address(reward));
        assertEq(supplyAdj.burned(), 0.5 ether);
        assertGt(controller.recycledAmountPerEpoch(0, address(reward)), 0);
    }

    function testRecycleUndistributedRevertsWhenEpochActive() public {
        vm.prank(address(tracker));
        controller.recordUndistributed(1, address(reward), 1);
        vm.expectRevert(KaskadRewardsController.EpochNotFinished.selector);
        controller.recycleUndistributed(1, address(reward));
    }

    function testRecycleUndistributedRevertsNothing() public {
        vm.warp(block.timestamp + 31 days);
        vm.expectRevert(KaskadRewardsController.NothingToRecycle.selector);
        controller.recycleUndistributed(0, address(reward));
    }

    function testUpdateRewardIndexForTracker() public {
        vm.prank(address(tracker));
        uint256 idx = controller.updateRewardIndexForTracker(
            address(aToken),
            address(reward),
            1,
            0 // no epoch clamping
        );
        assertGt(idx, 0);
    }

    function testClaimRewardsCallsTrackerAndTransfers() public {
        reward.mint(address(controller), 200 ether);
        address[] memory assets = new address[](1);
        assets[0] = address(aToken);
        uint256 claimed = controller.claimRewards(
            assets,
            type(uint256).max,
            address(this),
            address(reward)
        );
        // claim includes initial accrued (100 ether) + pending from _updateDataMultiple
        assertGe(claimed, 100 ether);
        assertEq(reward.balanceOf(address(this)), claimed);
        assertEq(tracker.lastUser(), address(this));
    }

    function testClaimAllRewardsAggregates() public {
        reward.mint(address(controller), 200 ether);
        address[] memory assets = new address[](1);
        assets[0] = address(aToken);
        (address[] memory rewardsList, uint256[] memory amounts) = controller
            .claimAllRewards(assets, address(this));
        assertEq(rewardsList[0], address(reward));
        // claim includes initial accrued (100 ether) + pending from _updateDataMultiple
        assertGe(amounts[0], 100 ether);
        assertEq(reward.balanceOf(address(this)), amounts[0]);
    }

    function testHandleActionForwardsToTracker() public {
        controller.handleAction(address(this), 1, 1);
        assertTrue(tracker.handleCalled());
    }
}

contract StrategyCoverageTest is Test {
    StrategyHarness internal strategy;
    MockProvider internal provider;
    MockPool internal pool;
    MockDataProvider internal data;
    MockOracle internal oracle;
    ERC20Mintable internal basket;
    ERC20Mintable internal aToken;
    ERC20Mintable internal debt;
    ERC20Mintable internal underlying;
    KSKD internal kskd;
    MockGovernor internal gov;

    function setUp() public {
        oracle = new MockOracle();
        pool = new MockPool();
        data = new MockDataProvider();
        basket = new ERC20Mintable("B", "B", 18);
        underlying = new ERC20Mintable("U", "U", 18);
        kskd = new KSKD(
            "K",
            "K",
            address(this),
            address(this),
            address(this),
            address(this)
        );
        gov = new MockGovernor();
        aToken = new ERC20Mintable("a", "a", 18);
        debt = new ERC20Mintable("d", "d", 18);
        address[] memory reserves = new address[](1);
        reserves[0] = address(underlying);
        pool.setReserves(reserves);
        data.setReserveTokens(
            address(underlying),
            address(aToken),
            address(debt)
        );
        oracle.setPrice(address(underlying), 2e8);
        provider = new MockProvider(
            address(oracle),
            address(pool),
            address(data)
        );
        strategy = new StrategyHarness(
            basket,
            kskd,
            provider,
            address(this),
            block.timestamp
        );
        strategy.initialize(KaskadGovernor(address(gov)), address(0xBEEF));
        vm.prank(address(gov));
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 1);
        vm.prank(address(gov));
        strategy.applyDecision(
            DecisionParams.Decision.TVL_MIN_SUPPLY_UPTIME_BPS,
            1
        );
        vm.prank(address(gov));
        strategy.applyDecision(DecisionParams.Decision.BORROWER_MIN_LTV_BPS, 1);
        vm.prank(address(gov));
        strategy.applyDecision(
            DecisionParams.Decision.BORROWER_MIN_UPTIME_BPS,
            1
        );
    }

    function testApplyDecisionCoversAllBranches() public {
        vm.startPrank(address(gov));
        strategy.applyDecision(DecisionParams.Decision.TVL_MIN_SUPPLY_USD, 1);
        strategy.applyDecision(
            DecisionParams.Decision.TVL_MIN_SUPPLY_UPTIME_BPS,
            200
        );
        strategy.applyDecision(
            DecisionParams.Decision.BORROWER_MIN_LTV_BPS,
            300
        );
        strategy.applyDecision(
            DecisionParams.Decision.BORROWER_MIN_UPTIME_BPS,
            400
        );
        strategy.applyDecision(
            DecisionParams.Decision.EMISSION_SUPPLIERS_SHARE_BPS,
            500
        );
        strategy.applyDecision(
            DecisionParams.Decision.UNDISTRIBUTED_TO_NEXT_EPOCH_BPS,
            600
        );
        strategy.applyDecision(
            DecisionParams.Decision.DAO_TVL_INCENTIVES_SHARE_BPS,
            700
        );
        strategy.applyDecision(DecisionParams.Decision.DAO_BURN_SHARE_BPS, 800);
        strategy.applyDecision(
            DecisionParams.Decision.DAO_KASPA_CORE_SHARE_BPS,
            900
        );
        strategy.applyDecision(
            DecisionParams.Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS,
            1000
        );
        vm.stopPrank();
    }

    function testEligibilityChecksAndSync() public {
        pool.setAccountData(110e8, 100e8, 1700);
        address tracker = address(0xACE);
        strategy.setActivityTracker(tracker);
        vm.prank(tracker);
        strategy.syncParticipation(address(this));
        vm.warp(block.timestamp + 2 hours);
        assertTrue(
            strategy.isEligibleSupplier(address(this), gov.currentEpoch())
        );
        assertTrue(
            strategy.isEligibleBorrower(address(this), gov.currentEpoch())
        );
    }

    function testTotalCollateralAndDebtBase() public {
        aToken.mint(address(1), 1e20);
        debt.mint(address(1), 5e19);
        uint256 tvl = strategy.getProtocolTVL();
        assertGt(tvl, 0);
    }
}
