// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {DataTypes} from "@aave-v3-origin/src/contracts/protocol/libraries/types/DataTypes.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {
    EpochFeeDistributor,
    IKaskadGovernorView,
    IActivityTrackerView,
    ICollector,
    IRewardsControllerLike
} from "../../src/revenue-splitter/EpochFeeDistributor.sol";

contract MockGovernor {
    mapping(uint256 => bool) public epochFinalized;
    mapping(uint256 => mapping(uint8 => uint16)) public decisions;
    mapping(uint256 => mapping(address => mapping(uint8 => bool))) public hasVoted;

    function setFinalized(uint256 epoch, bool v) external {
        epochFinalized[epoch] = v;
    }

    function setDecision(uint256 epoch, uint8 d, uint16 v) external {
        decisions[epoch][d] = v;
    }

    function setVoted(uint256 epoch, address user, uint8 d, bool v) external {
        hasVoted[epoch][user][d] = v;
    }

    function epochDecision(uint256 epoch, uint8 d) external view returns (uint16) {
        return decisions[epoch][d];
    }
}

contract FlowToken is ERC20 {
    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract FlowAToken is ERC20 {
    constructor() ERC20("Flow aToken", "faToken") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function redeem(address from, IERC20 underlying, uint256 amount, address to) external {
        _burn(from, amount);
        underlying.transfer(to, amount);
    }
}

contract FlowCollector {
    function transfer(IERC20 token, address recipient, uint256 amount) external {
        token.transfer(recipient, amount);
    }
}

contract FlowPool {
    address[] internal reserves;
    mapping(address => address) internal aTokens;
    uint256 public mintToTreasuryCalls;

    function addReserve(address underlying, address aToken) external {
        reserves.push(underlying);
        aTokens[underlying] = aToken;
    }

    function getReservesList() external view returns (address[] memory) {
        return reserves;
    }

    function mintToTreasury(address[] calldata) external {
        ++mintToTreasuryCalls;
    }

    function getReserveData(address asset) external view returns (DataTypes.ReserveDataLegacy memory data) {
        data.aTokenAddress = aTokens[asset];
    }

    function withdraw(address asset, uint256 amount, address to) external returns (uint256) {
        FlowAToken(aTokens[asset]).redeem(msg.sender, IERC20(asset), amount, to);
        return amount;
    }
}

contract FlowTracker {
    mapping(address => mapping(uint256 => uint256)) internal totalTwab;
    mapping(address => mapping(address => mapping(uint256 => uint256))) internal userTwab;
    mapping(address => mapping(address => mapping(uint256 => uint256))) internal snapshots;

    function setTotalTwab(address asset, uint256 epoch, uint256 amount) external {
        totalTwab[asset][epoch] = amount;
    }

    function setUserTwab(address user, address asset, uint256 epoch, uint256 amount) external {
        userTwab[user][asset][epoch] = amount;
    }

    function setSnapshot(address asset, address reward, uint256 epoch, uint256 index) external {
        snapshots[asset][reward][epoch] = index;
    }

    function getUserTwabForEpoch(address user, address asset, uint256 epoch) external view returns (uint256) {
        return userTwab[user][asset][epoch];
    }

    function getTotalSupplyTwabForEpoch(address asset, uint256 epoch) external view returns (uint256) {
        return totalTwab[asset][epoch];
    }

    function epochIndexSnapshot(address asset, address reward, uint256 epoch) external view returns (uint256) {
        return snapshots[asset][reward][epoch];
    }
}

contract FlowRewardsController {
    address[] internal assets;
    uint256 public syncCalls;
    uint256 public lastMaxEpochs;

    function addAsset(address asset) external {
        assets.push(asset);
    }

    function getAssetsList() external view returns (address[] memory) {
        return assets;
    }

    function syncEpochs(uint256 maxEpochs) external returns (uint256) {
        ++syncCalls;
        lastMaxEpochs = maxEpochs;
        return 1;
    }
}

contract SplitHarness is EpochFeeDistributor {
    constructor(Config memory c) EpochFeeDistributor(c) {}

    function computeSplit(uint256 epoch, uint256 amount) external view returns (SplitAmounts memory) {
        return _computeSplit(epoch, amount);
    }
}

contract EpochFeeDistributorUnitTest is Test {
    SplitHarness dist;
    MockGovernor gov;
    address owner = makeAddr("owner");

    function setUp() public {
        gov = new MockGovernor();
        dist = new SplitHarness(
            EpochFeeDistributor.Config({
                pool: IPool(makeAddr("pool")),
                collector: ICollector(makeAddr("collector")),
                kskd: makeAddr("kskd"),
                governor: IKaskadGovernorView(address(gov)),
                tracker: IActivityTrackerView(makeAddr("tracker")),
                rewardsController: IRewardsControllerLike(makeAddr("rc")),
                operationalTreasury: makeAddr("ops"),
                supplyAdjustment: makeAddr("burn"),
                coreWallet: makeAddr("core"),
                daoReserve: makeAddr("reserve"),
                owner: owner
            })
        );
    }

    function _setRatios(uint16 d7, uint16 d8, uint16 d9) internal {
        gov.setDecision(0, 7, d7);
        gov.setDecision(0, 8, d8);
        gov.setDecision(0, 9, d9);
    }

    function testSplitUnderHundred() public {
        _setRatios(5000, 1500, 500);
        EpochFeeDistributor.SplitAmounts memory s = dist.computeSplit(0, 1_000_000);
        assertEq(s.operational, 350_000);
        uint256 dao = 650_000;
        assertEq(s.voters, (dao * 5000) / 10_000);
        assertEq(s.buyback, (dao * 1500) / 10_000);
        assertEq(s.core, (dao * 500) / 10_000);
        assertEq(s.reserve, dao - s.voters - s.buyback - s.core);
        assertGt(s.reserve, 0);
        assertEq(s.operational + s.voters + s.buyback + s.core + s.reserve, 1_000_000);
    }

    function testSplitOverHundredNormalizes() public {
        _setRatios(7712, 1980, 604);
        EpochFeeDistributor.SplitAmounts memory s = dist.computeSplit(0, 1_000_000);
        uint256 dao = 650_000;
        assertEq(s.voters, (dao * 7712) / 10_296);
        assertEq(s.buyback, (dao * 1980) / 10_296);
        assertEq(s.core, (dao * 604) / 10_296);
        assertLt(s.reserve, 3);
        assertEq(s.operational + s.voters + s.buyback + s.core + s.reserve, 1_000_000);
    }

    function testFuzzSplitConservation(uint16 d7, uint16 d8, uint16 d9, uint96 amount) public {
        d7 = uint16(bound(d7, 0, 10_000));
        d8 = uint16(bound(d8, 0, 10_000));
        d9 = uint16(bound(d9, 0, 10_000));
        _setRatios(d7, d8, d9);
        EpochFeeDistributor.SplitAmounts memory s = dist.computeSplit(0, amount);
        assertEq(s.operational + s.voters + s.buyback + s.core + s.reserve, amount);
    }

    function testHasVotedAnyScansAllDecisions() public {
        address user = makeAddr("user");
        assertFalse(dist.hasVotedAny(0, user));
        gov.setVoted(0, user, 10, true);
        assertTrue(dist.hasVotedAny(0, user));
    }

    function testPauseBlocksSettleAndClaim() public {
        vm.prank(owner);
        dist.pause();

        vm.expectRevert(abi.encodeWithSelector(bytes4(keccak256("EnforcedPause()"))));
        dist.settleEpoch(0);

        uint256[] memory epochs = new uint256[](1);
        vm.expectRevert(abi.encodeWithSelector(bytes4(keccak256("EnforcedPause()"))));
        dist.claimFees(epochs);

        vm.prank(owner);
        dist.unpause();
        gov.setFinalized(0, false);
        vm.expectRevert(abi.encodeWithSelector(EpochFeeDistributor.EpochNotFinalized.selector, 0));
        dist.settleEpoch(0);
    }

    function testWiringZeroChecksAndOwnership() public {
        vm.startPrank(owner);
        vm.expectRevert(EpochFeeDistributor.ZeroAddress.selector);
        dist.setGovernor(address(0));
        vm.expectRevert(EpochFeeDistributor.ZeroAddress.selector);
        dist.setDaoReserve(address(0));
        dist.setDaoReserve(makeAddr("newReserve"));
        assertEq(dist.daoReserve(), makeAddr("newReserve"));
        vm.stopPrank();

        vm.prank(makeAddr("rando"));
        vm.expectRevert();
        dist.setDaoReserve(makeAddr("x"));

        vm.prank(owner);
        dist.transferOwnership(makeAddr("next"));
        assertEq(dist.owner(), owner);
        vm.prank(makeAddr("next"));
        dist.acceptOwnership();
        assertEq(dist.owner(), makeAddr("next"));
    }

    function testUnsettledEpochGuards() public {
        uint256[] memory epochs = new uint256[](1);
        epochs[0] = 5;
        vm.expectRevert(abi.encodeWithSelector(EpochFeeDistributor.EpochNotSettled.selector, 5));
        dist.claimFees(epochs);

        vm.startPrank(owner);
        vm.expectRevert(abi.encodeWithSelector(EpochFeeDistributor.EpochNotSettled.selector, 5));
        dist.sweep(5);
        vm.expectRevert(abi.encodeWithSelector(EpochFeeDistributor.EpochNotSettled.selector, 5));
        dist.cancelEpoch(5);
        vm.stopPrank();
    }
}

contract EpochFeeDistributorFlowTest is Test {
    EpochFeeDistributor internal dist;
    MockGovernor internal governor;
    FlowTracker internal tracker;
    FlowRewardsController internal rewardsController;
    FlowCollector internal collector;
    FlowPool internal pool;
    FlowToken internal underlying;
    FlowToken internal unitsAsset;
    FlowAToken internal aToken;

    address internal kskd = makeAddr("kskd");
    address internal voterOne = makeAddr("voterOne");
    address internal voterTwo = makeAddr("voterTwo");
    address internal operationalTreasury = makeAddr("operationalTreasury");
    address internal supplyAdjustment = makeAddr("supplyAdjustment");
    address internal coreWallet = makeAddr("coreWallet");
    address internal daoReserve = makeAddr("daoReserve");

    function setUp() public {
        vm.warp(1_000_000);

        governor = new MockGovernor();
        tracker = new FlowTracker();
        rewardsController = new FlowRewardsController();
        collector = new FlowCollector();
        pool = new FlowPool();
        underlying = new FlowToken("Flow USD", "fUSD");
        unitsAsset = new FlowToken("Flow Units", "fUNIT");
        aToken = new FlowAToken();

        pool.addReserve(address(underlying), address(aToken));
        rewardsController.addAsset(address(unitsAsset));
        tracker.setSnapshot(address(unitsAsset), kskd, 0, 1 ether);
        tracker.setTotalTwab(address(unitsAsset), 0, 100 ether);
        tracker.setUserTwab(voterOne, address(unitsAsset), 0, 40 ether);
        tracker.setUserTwab(voterTwo, address(unitsAsset), 0, 60 ether);

        governor.setFinalized(0, true);
        governor.setDecision(0, 7, 5000);
        governor.setDecision(0, 8, 1500);
        governor.setDecision(0, 9, 500);
        governor.setVoted(0, voterOne, 7, true);
        governor.setVoted(0, voterTwo, 7, true);

        dist = new EpochFeeDistributor(
            EpochFeeDistributor.Config({
                pool: IPool(address(pool)),
                collector: ICollector(address(collector)),
                kskd: kskd,
                governor: IKaskadGovernorView(address(governor)),
                tracker: IActivityTrackerView(address(tracker)),
                rewardsController: IRewardsControllerLike(address(rewardsController)),
                operationalTreasury: operationalTreasury,
                supplyAdjustment: supplyAdjustment,
                coreWallet: coreWallet,
                daoReserve: daoReserve,
                owner: address(this)
            })
        );

        aToken.mint(address(collector), 1_000 ether);
        underlying.mint(address(aToken), 1_000 ether);
    }

    function _settle() internal {
        dist.settleEpoch(0);
    }

    function _singleEpoch() internal pure returns (uint256[] memory epochs) {
        epochs = new uint256[](1);
    }

    function testSettleAndClaimFullFlow() public {
        _settle();

        assertEq(pool.mintToTreasuryCalls(), 1);
        assertEq(rewardsController.syncCalls(), 1);
        assertEq(rewardsController.lastMaxEpochs(), 0);
        assertEq(dist.nextEpochToSettle(), 1);
        assertEq(dist.totalUnits(0), 100 ether);
        assertEq(dist.feePool(0, address(underlying)), 325 ether);
        assertEq(dist.reservedBalance(address(underlying)), 325 ether);
        assertEq(underlying.balanceOf(operationalTreasury), 350 ether);
        assertEq(underlying.balanceOf(supplyAdjustment), 97.5 ether);
        assertEq(underlying.balanceOf(coreWallet), 32.5 ether);
        assertEq(underlying.balanceOf(daoReserve), 195 ether);

        (address[] memory tokens, uint256[] memory amounts) = dist.claimableFor(voterOne, 0);
        assertEq(tokens.length, 1);
        assertEq(tokens[0], address(underlying));
        assertEq(amounts[0], 130 ether);

        uint256[] memory epochs = _singleEpoch();
        vm.prank(voterOne);
        dist.claimFees(epochs);
        vm.prank(voterTwo);
        dist.claimFees(epochs);

        assertEq(underlying.balanceOf(voterOne), 130 ether);
        assertEq(underlying.balanceOf(voterTwo), 195 ether);
        assertEq(dist.claimedFromPool(0, address(underlying)), 325 ether);
        assertEq(dist.reservedBalance(address(underlying)), 0);
        assertEq(underlying.balanceOf(address(dist)), 0);

        vm.prank(voterOne);
        vm.expectRevert(EpochFeeDistributor.NothingClaimable.selector);
        dist.claimFees(epochs);
    }

    function testCancelReleasesUnclaimedPool() public {
        _settle();
        dist.cancelEpoch(0);

        (, bool swept, bool cancelled, bool anyClaim) = dist.epochInfo(0);
        assertFalse(swept);
        assertTrue(cancelled);
        assertFalse(anyClaim);
        assertEq(dist.claimedFromPool(0, address(underlying)), 325 ether);
        assertEq(dist.reservedBalance(address(underlying)), 0);
        assertEq(underlying.balanceOf(daoReserve), 520 ether);
    }

    function testSweepReleasesUnclaimedRemainder() public {
        _settle();

        uint256[] memory epochs = _singleEpoch();
        vm.prank(voterOne);
        dist.claimFees(epochs);

        dist.setSweepDelay(1 days);
        vm.warp(block.timestamp + 1 days);
        dist.sweep(0);

        (, bool swept, bool cancelled, bool anyClaim) = dist.epochInfo(0);
        assertTrue(swept);
        assertFalse(cancelled);
        assertTrue(anyClaim);
        assertEq(dist.claimedFromPool(0, address(underlying)), 325 ether);
        assertEq(dist.reservedBalance(address(underlying)), 0);
        assertEq(underlying.balanceOf(daoReserve), 390 ether);
    }
}
