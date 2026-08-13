// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20Detailed} from "@aave-v3-origin/src/contracts/dependencies/openzeppelin/contracts/IERC20Detailed.sol";
import {IPoolAddressesProvider} from "@aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {IPriceOracleSentinel} from "@aave-v3-origin/src/contracts/interfaces/IPriceOracleSentinel.sol";
import {AaveProtocolDataProvider} from "@aave-v3-origin/src/contracts/helpers/AaveProtocolDataProvider.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";

import {KaskadGovernor} from "./KaskadGovernor.sol";
import {KSKD} from "../KSKD.sol";
import {DecisionParams} from "../utils/DecisionParams.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";
import {StKSKDVault} from "../pools/StKSKDVault.sol";

contract KaskadStrategy is
    Initializable,
    ReentrancyGuard,
    Ownable2Step,
    IKaskadStrategy,
    DecisionParams,
    EpochConfig
{
    using SafeERC20 for IERC20;

    error StrategyZeroAddress();
    error StrategyZeroAmount();
    error StrategyInvalidRange();
    error StrategyInvalidLambda();
    error StrategyNotGovernor();
    error StrategyEpochNotFinalized();
    error StrategyInsufficientStake();
    error StrategyUnauthorizedReserve();
    error StrategyManualDepositsDisabled();
    error StrategyDecisionNotSupported();
    error StrategyOracleSentinelCheckFailed();
    error StrategyOnlyActivityTracker();
    error StrategyValueOutOfBounds();

    event Staked(address indexed user, uint256 amount);
    event Unstaked(address indexed user, uint256 amount);
    event RewardsRecorded(uint256 indexed epoch, uint256 amount);
    event BurnExecuted(uint256 indexed epoch, uint256 amount);
    event CoefficientsUpdated(
        uint256 lambdaTvl,
        uint256 lambdaStake,
        uint256 phi
    );
    event VoteNotified(address indexed user, uint256 totalVotes);
    event SupplierDepositThresholdUpdated(uint256 minUsd);
    event SupplierUptimeThresholdUpdated(uint16 minBps);
    event BorrowerLtvThresholdUpdated(uint16 minBps);
    event BorrowerUptimeThresholdUpdated(uint16 minBps);
    event ReservesRefreshed(address[] reserves);
    event ParticipationSynced(
        address indexed user,
        uint256 indexed epoch,
        uint256 collateralBase,
        uint256 debtBase
    );
    event EmissionSplitUpdated(uint16 valueBps);
    event CashflowToVotersShareUpdated(uint16 valueBps);
    event SupplyAdjustmentShareUpdated(uint16 valueBps);
    event CoreFundingShareUpdated(uint16 valueBps);
    event MilestoneSplitUpdated(uint16 valueBps);
    event UndistributedSplitUpdated(uint16 valueBps);
    event SupplierEligibilityReset(address indexed account);
    event BorrowerEligibilityReset(address indexed account);
    event ParticipationSyncedForVoting(
        address indexed account,
        uint256 indexed epoch,
        uint256 collateralBase,
        uint256 debtBase
    );
    event ActivityTrackerSet(address indexed tracker);
    event CooldownReset(address indexed user, uint64 timestamp);
    event CooldownSkipped(address indexed user, uint256 deltaBps);
    event VotingSnapshotRecorded(
        address indexed account,
        uint256 indexed epoch,
        uint256 collateralBase
    );
    event ProtocolSnapshotRecorded(
        uint256 indexed epoch,
        uint256 collateralBase,
        uint256 debtBase
    );
    event VotingStakeLocked(
        address indexed account,
        uint256 indexed epoch,
        uint256 shares,
        uint256 lockedUntil
    );

    uint256 private constant PRECISION = 1e18;

    struct VotingSnapshot {
        uint256 supplierBase;
        uint256 userLtvBps;
        uint64 supplierEligibleSince;
        uint64 borrowerEligibleSince;
        bool recorded;
    }

    struct ProtocolSnapshot {
        uint256 collateralBase;
        uint256 debtBase;
        bool recorded;
    }

    uint256 public constant VOTING_COOLDOWN = 1 hours;

    uint256 public constant COOLDOWN_THRESHOLD_BPS = 100;

    IERC20 public immutable basketToken;
    KSKD public immutable kskd;

    KaskadGovernor public governor;

    IPoolAddressesProvider public immutable addressesProvider;
    StKSKDVault public stKskdVault;

    mapping(address => uint256) public lifetimeVotes;
    mapping(address => mapping(uint256 => uint256))
        public epochLifetimeVotesSnapshotPlusOne;
    mapping(address => mapping(uint256 => bool)) public epochStakeLockApplied;
    mapping(address => mapping(uint256 => bool))
        public epochLifetimeVoteCounted;

    uint256 public lambdaTvl = 1e18;
    uint256 public lambdaStake = 1e18;
    uint256 public phi = 1e16;

    mapping(address => UserEpochState) public userEpochState;

    uint256 public supplierDepositMinUsd = 100 * 1e8;
    uint16 public supplierUptimeThresholdBps = 9000;
    uint16 public borrowerLtvThresholdBps = 1500;
    uint16 public borrowerUptimeThresholdBps = 5500;
    uint16 public emissionSplitBps = 5000;
    uint16 public cashflowToVotersBpsGov = 5000;
    uint16 public supplyAdjustmentShareBpsGov = 1500;
    uint16 public coreFundingShareBpsGov = 500;
    uint16 public milestoneTvlVsVestedBps = 5000;
    uint16 public undistributedToNextEpochBps = 5000;

    uint256 private constant SUPPLIER_DEPOSIT_MIN_USD = 100 * 1e8;
    uint256 private constant SUPPLIER_DEPOSIT_MAX_USD = 115 * 1e8;

    uint256 private constant STAKE_BOOST_MAX = 1e18;
    uint256 private constant STAKE_HALF_LIFE = 180 days;
    uint16 private constant SUPPLIER_UPTIME_MIN_BPS = 8000;
    uint16 private constant SUPPLIER_UPTIME_MAX_BPS = 9250;
    uint16 private constant BORROWER_LTV_MIN_BPS = 1500;
    uint16 private constant BORROWER_LTV_MAX_BPS = 2000;
    uint16 private constant BORROWER_UPTIME_MIN_BPS = 5000;
    uint16 private constant BORROWER_UPTIME_MAX_BPS = 6000;

    address[] public reserveList;
    uint256 public reserveCount;
    address public activityTracker;
    uint256 public cachedTVL;
    uint256 public cachedDebt;
    mapping(address => uint256) public userLastLtvBps;
    mapping(address => mapping(uint256 => VotingSnapshot))
        public votingSnapshots;
    mapping(uint256 => ProtocolSnapshot) public protocolSnapshots;

    struct UserBaseTwab {
        uint256 cumSupplier;
        uint256 cumBorrower;
        uint64 lastUpdate;
        uint64 lastEpoch;
    }
    mapping(address => UserBaseTwab) public userBaseTwab;
    mapping(address => mapping(uint256 => uint256))
        public userEpochStartCumSupplier;
    mapping(address => mapping(uint256 => uint256))
        public userEpochStartCumBorrower;

    modifier onlyGovernor() {
        if (msg.sender != address(governor)) revert StrategyNotGovernor();
        _;
    }

    modifier onlyActivityTracker() {
        if (msg.sender != activityTracker) revert StrategyOnlyActivityTracker();
        _;
    }

    constructor(
        IERC20 basketToken_,
        KSKD kskd_,
        IPoolAddressesProvider provider_,
        address admin_,
        uint256 epochStartTimestamp,
        uint256 epochDuration
    ) Ownable(admin_) EpochConfig(epochStartTimestamp, epochDuration) {
        if (
            address(basketToken_) == address(0) ||
            address(kskd_) == address(0) ||
            address(provider_) == address(0)
        ) revert StrategyZeroAddress();

        basketToken = basketToken_;
        kskd = kskd_;
        addressesProvider = provider_;

        _initReserves();
    }

    function priceOracle() public view returns (IAaveOracle) {
        return _currentPriceOracle();
    }

    function dataProvider() public view returns (AaveProtocolDataProvider) {
        return _currentDataProvider();
    }

    function initialize(
        KaskadGovernor governor_,
        address stKskdVault_
    ) external initializer {
        if (address(governor_) == address(0) || stKskdVault_ == address(0)) {
            revert StrategyZeroAddress();
        }

        governor = governor_;
        stKskdVault = StKSKDVault(stKskdVault_);
    }

    function setActivityTracker(address tracker) external onlyOwner {
        if (tracker == address(0)) revert StrategyZeroAddress();
        activityTracker = tracker;
        emit ActivityTrackerSet(tracker);
    }

    function setCoefficients(
        uint256 lambdaTvl_,
        uint256 lambdaStake_,
        uint256 phi_
    ) external onlyOwner {
        if (lambdaTvl_ == 0 || lambdaStake_ == 0) {
            revert StrategyInvalidLambda();
        }
        lambdaTvl = lambdaTvl_;
        lambdaStake = lambdaStake_;
        phi = phi_;
        emit CoefficientsUpdated(lambdaTvl, lambdaStake, phi);
    }

    function votingWeight(
        address account
    ) external view virtual override returns (uint256) {
        return _votingWeight(account);
    }

    function _votingWeight(address account) internal view returns (uint256) {
        uint256 govEpoch = governor.currentEpoch();
        if (govEpoch == 0) return 0;

        uint256 epoch = govEpoch - 1;
        uint256 epochEnd = EpochConfig.end(epoch);
        uint256 votingEnd = epochEnd + (DURATION / 4);
        if (block.timestamp < epochEnd || block.timestamp >= votingEnd)
            return 0;

        uint256 tvlComponent = _calculateTvlComponent(account);
        if (tvlComponent == 0) {
            return 0;
        }
        uint256 loyaltyTerm = _calculateLoyaltyTerm(
            account,
            epoch,
            epochEnd - 1
        );
        if (loyaltyTerm == 0) return 0;
        return tvlComponent + loyaltyTerm;
    }

    function _calculateTvlComponent(
        address account
    ) internal view returns (uint256) {
        uint256 govEpoch = governor.currentEpoch();
        if (govEpoch == 0) {
            UserEpochState storage state = userEpochState[account];
            uint256 liveSupplyTerm = _calculateSupplyTerm(state, 0);
            uint256 liveBorrowTerm = _calculateBorrowTerm(account, state, 0);
            return (lambdaTvl * (liveSupplyTerm + liveBorrowTerm)) / PRECISION;
        }

        uint256 epoch = govEpoch - 1;
        VotingSnapshot storage snapshot = votingSnapshots[account][epoch];
        if (!snapshot.recorded) {
            return 0;
        }

        ProtocolSnapshot storage protocolSnapshot = protocolSnapshots[epoch];
        uint256 supplyTerm = _calculateSnapshotSupplyTerm(
            account,
            snapshot,
            protocolSnapshot,
            epoch
        );
        uint256 borrowTerm = _calculateSnapshotBorrowTerm(
            account,
            snapshot,
            protocolSnapshot,
            epoch
        );

        return (lambdaTvl * (supplyTerm + borrowTerm)) / PRECISION;
    }

    function _calculateSupplyTerm(
        UserEpochState storage state,
        uint256 epoch
    ) internal view returns (uint256) {
        uint256 collateralBase = state.supplierBase;

        if (state.lastSyncTimestamp + VOTING_COOLDOWN > block.timestamp) {
            return 0;
        }

        uint256 protocolCollateral = _totalCollateralBase();
        if (protocolCollateral == 0 || collateralBase < supplierDepositMinUsd) {
            return 0;
        }

        uint64 eligibleSince = state.supplierEligibleSince;
        if (eligibleSince == 0) {
            return 0;
        }

        uint16 uptimeBps = _calculateUptimeBps(eligibleSince, epoch);
        if (uptimeBps < supplierUptimeThresholdBps) {
            return 0;
        }

        uint256 supplyTerm = (collateralBase * PRECISION) / protocolCollateral;
        return (supplyTerm * uptimeBps) / 10_000;
    }

    function _calculateBorrowTerm(
        address account,
        UserEpochState storage state,
        uint256 epoch
    ) internal view returns (uint256) {
        uint256 debtBase = state.borrowerBase;

        if (state.lastSyncTimestamp + VOTING_COOLDOWN > block.timestamp) {
            return 0;
        }

        IPool pool = IPool(addressesProvider.getPool());
        (, , , , uint256 userLtv, ) = pool.getUserAccountData(account);

        uint256 protocolDebt = _totalDebtBase();
        if (
            protocolDebt == 0 ||
            debtBase == 0 ||
            userLtv < borrowerLtvThresholdBps
        ) {
            return 0;
        }

        uint64 eligibleSince = state.borrowerEligibleSince;
        if (eligibleSince == 0) {
            return 0;
        }

        uint16 uptimeBps = _calculateUptimeBps(eligibleSince, epoch);
        if (uptimeBps < borrowerUptimeThresholdBps) {
            return 0;
        }

        uint256 borrowTerm = (debtBase * PRECISION) / protocolDebt;
        return (borrowTerm * uptimeBps) / 10_000;
    }

    function _calculateSnapshotSupplyTerm(
        address account,
        VotingSnapshot storage snapshot,
        ProtocolSnapshot storage protocolSnapshot,
        uint256 epoch
    ) internal view returns (uint256) {
        uint256 protocolCollateral = protocolSnapshot.collateralBase;
        if (protocolCollateral == 0) return 0;

        uint256 collateralBase = _getSupplierBaseTwab(account, epoch);
        if (collateralBase < supplierDepositMinUsd) return 0;

        uint64 eligibleSince = snapshot.supplierEligibleSince;
        if (eligibleSince == 0) return 0;

        uint16 uptimeBps = _calculateUptimeBps(eligibleSince, epoch);
        if (uptimeBps < supplierUptimeThresholdBps) return 0;

        uint256 supplyTerm = (collateralBase * PRECISION) / protocolCollateral;
        return (supplyTerm * uptimeBps) / 10_000;
    }

    function _calculateSnapshotBorrowTerm(
        address account,
        VotingSnapshot storage snapshot,
        ProtocolSnapshot storage protocolSnapshot,
        uint256 epoch
    ) internal view returns (uint256) {
        uint256 protocolDebt = protocolSnapshot.debtBase;
        if (protocolDebt == 0 || snapshot.userLtvBps < borrowerLtvThresholdBps)
            return 0;

        uint256 debtBase = _getBorrowerBaseTwab(account, epoch);
        if (debtBase == 0) return 0;

        uint64 eligibleSince = snapshot.borrowerEligibleSince;
        if (eligibleSince == 0) return 0;

        uint16 uptimeBps = _calculateUptimeBps(eligibleSince, epoch);
        if (uptimeBps < borrowerUptimeThresholdBps) return 0;

        uint256 borrowTerm = (debtBase * PRECISION) / protocolDebt;
        return (borrowTerm * uptimeBps) / 10_000;
    }

    function _updateUserBaseTwab(
        address account,
        uint256 oldSupplier,
        uint256 oldBorrower,
        uint256 currentEpoch
    ) internal {
        UserBaseTwab storage twab = userBaseTwab[account];
        uint256 lastUpdate = twab.lastUpdate;

        if (lastUpdate == 0) {
            twab.lastUpdate = uint64(block.timestamp);
            twab.lastEpoch = uint64(currentEpoch);
            return;
        }

        uint256 cumSBefore = twab.cumSupplier;
        uint256 cumBBefore = twab.cumBorrower;
        uint256 lastEpoch = twab.lastEpoch;

        if (currentEpoch > lastEpoch) {
            for (uint256 e = lastEpoch + 1; e <= currentEpoch; ++e) {
                uint256 epochStart = EpochConfig.start(e);
                userEpochStartCumSupplier[account][e] =
                    cumSBefore +
                    oldSupplier *
                    (epochStart - lastUpdate);
                userEpochStartCumBorrower[account][e] =
                    cumBBefore +
                    oldBorrower *
                    (epochStart - lastUpdate);
            }
            twab.lastEpoch = uint64(currentEpoch);
        }

        uint256 elapsed = block.timestamp - lastUpdate;
        twab.cumSupplier = cumSBefore + oldSupplier * elapsed;
        twab.cumBorrower = cumBBefore + oldBorrower * elapsed;
        twab.lastUpdate = uint64(block.timestamp);
    }

    function _getSupplierBaseTwab(
        address account,
        uint256 epoch
    ) internal view returns (uint256) {
        UserBaseTwab storage twab = userBaseTwab[account];
        uint256 lastUpdate = twab.lastUpdate;
        if (lastUpdate == 0) return 0;

        uint256 epochStart = EpochConfig.start(epoch);
        uint256 epochEnd = EpochConfig.end(epoch);
        uint256 cumStored = twab.cumSupplier;
        uint256 lastEpoch = twab.lastEpoch;
        uint256 currentValue = userEpochState[account].supplierBase;

        uint256 cumAtStart;
        if (epoch <= lastEpoch) {
            cumAtStart = userEpochStartCumSupplier[account][epoch];
        } else if (lastUpdate <= epochStart) {
            cumAtStart = cumStored + currentValue * (epochStart - lastUpdate);
        } else {
            cumAtStart = 0;
        }

        uint256 cumAtEnd;
        if (epoch + 1 <= lastEpoch) {
            cumAtEnd = userEpochStartCumSupplier[account][epoch + 1];
        } else if (lastUpdate >= epochEnd) {
            uint256 backfill = currentValue * (lastUpdate - epochEnd);
            if (cumStored <= backfill) return 0;
            cumAtEnd = cumStored - backfill;
        } else {
            cumAtEnd = cumStored + currentValue * (epochEnd - lastUpdate);
        }

        if (cumAtEnd <= cumAtStart) return 0;
        return (cumAtEnd - cumAtStart) / DURATION;
    }

    function _getBorrowerBaseTwab(
        address account,
        uint256 epoch
    ) internal view returns (uint256) {
        UserBaseTwab storage twab = userBaseTwab[account];
        uint256 lastUpdate = twab.lastUpdate;
        if (lastUpdate == 0) return 0;

        uint256 epochStart = EpochConfig.start(epoch);
        uint256 epochEnd = EpochConfig.end(epoch);
        uint256 cumStored = twab.cumBorrower;
        uint256 lastEpoch = twab.lastEpoch;
        uint256 currentValue = userEpochState[account].borrowerBase;

        uint256 cumAtStart;
        if (epoch <= lastEpoch) {
            cumAtStart = userEpochStartCumBorrower[account][epoch];
        } else if (lastUpdate <= epochStart) {
            cumAtStart = cumStored + currentValue * (epochStart - lastUpdate);
        } else {
            cumAtStart = 0;
        }

        uint256 cumAtEnd;
        if (epoch + 1 <= lastEpoch) {
            cumAtEnd = userEpochStartCumBorrower[account][epoch + 1];
        } else if (lastUpdate >= epochEnd) {
            uint256 backfill = currentValue * (lastUpdate - epochEnd);
            if (cumStored <= backfill) return 0;
            cumAtEnd = cumStored - backfill;
        } else {
            cumAtEnd = cumStored + currentValue * (epochEnd - lastUpdate);
        }

        if (cumAtEnd <= cumAtStart) return 0;
        return (cumAtEnd - cumAtStart) / DURATION;
    }

    function getSupplierBaseTwab(
        address account,
        uint256 epoch
    ) external view returns (uint256) {
        return _getSupplierBaseTwab(account, epoch);
    }

    function getBorrowerBaseTwab(
        address account,
        uint256 epoch
    ) external view returns (uint256) {
        return _getBorrowerBaseTwab(account, epoch);
    }

    function _calculateLoyaltyTerm(
        address account,
        uint256 epoch,
        uint256 snapshotTime
    ) internal view returns (uint256) {
        if (address(stKskdVault) != address(0)) {
            uint256 shares = stKskdVault.balanceAt(account, snapshotTime);
            if (shares > 0) {
                if (
                    stKskdVault.minBalanceBetween(
                        account,
                        snapshotTime,
                        block.timestamp
                    ) != shares
                ) return 0;
                if (
                    !epochStakeLockApplied[account][epoch] &&
                    !stKskdVault.canLockForVoting(account, shares)
                ) return 0;
                uint256 totalShares = stKskdVault.totalSupplyAt(snapshotTime);
                if (totalShares == 0) return 0;
                uint256 stakeComponent = _stakeComponent(
                    shares,
                    totalShares,
                    stKskdVault.holdingDurationAt(account, snapshotTime)
                );
                uint256 votesSnapshot = epochLifetimeVotesSnapshotPlusOne[
                    account
                ][epoch];
                uint256 votesForWeight = votesSnapshot == 0
                    ? lifetimeVotes[account]
                    : votesSnapshot - 1;
                uint256 loyaltyComponent = stakeComponent +
                    (phi * votesForWeight);
                return (lambdaStake * loyaltyComponent) / PRECISION;
            }
        }

        return 0;
    }

    function _stakeComponent(
        uint256 shares,
        uint256 totalShares,
        uint256 duration
    ) internal pure returns (uint256) {
        uint256 timeBoost = (duration * STAKE_BOOST_MAX) /
            (duration + STAKE_HALF_LIFE);
        uint256 shareRatio = (shares * PRECISION) / totalShares;
        return (shareRatio * timeBoost) / STAKE_BOOST_MAX;
    }

    function notifyVote(address voter) external override {
        if (msg.sender != address(governor)) revert StrategyNotGovernor();
        uint256 epoch = governor.currentEpoch() - 1;
        if (!epochLifetimeVoteCounted[voter][epoch]) {
            epochLifetimeVoteCounted[voter][epoch] = true;
            lifetimeVotes[voter] += 1;
        }
        if (!epochStakeLockApplied[voter][epoch]) {
            uint256 epochEnd = EpochConfig.end(epoch);
            uint256 shares = stKskdVault.balanceAt(voter, epochEnd - 1);
            epochStakeLockApplied[voter][epoch] = true;
            stKskdVault.lockForVoting(voter, epochEnd + (DURATION / 4), shares);
            emit VotingStakeLocked(
                voter,
                epoch,
                shares,
                epochEnd + (DURATION / 4)
            );
        }
        emit VoteNotified(voter, lifetimeVotes[voter]);
    }

    function applyDecision(
        DecisionParams.Decision decision,
        uint16 valueBps
    ) external override onlyGovernor {
        _validateDecisionValue(decision, valueBps);
        if (decision == DecisionParams.Decision.TVL_MIN_SUPPLY_USD) {

            supplierDepositMinUsd = uint256(valueBps) * 1e8;
            emit SupplierDepositThresholdUpdated(supplierDepositMinUsd);
        } else if (
            decision == DecisionParams.Decision.TVL_MIN_SUPPLY_UPTIME_BPS
        ) {
            supplierUptimeThresholdBps = valueBps;
            emit SupplierUptimeThresholdUpdated(valueBps);
        } else if (decision == DecisionParams.Decision.BORROWER_MIN_LTV_BPS) {
            borrowerLtvThresholdBps = valueBps;
            emit BorrowerLtvThresholdUpdated(valueBps);
        } else if (
            decision == DecisionParams.Decision.BORROWER_MIN_UPTIME_BPS
        ) {
            borrowerUptimeThresholdBps = valueBps;
            emit BorrowerUptimeThresholdUpdated(valueBps);
        } else if (
            decision == DecisionParams.Decision.EMISSION_SUPPLIERS_SHARE_BPS
        ) {
            emissionSplitBps = valueBps;
            emit EmissionSplitUpdated(valueBps);
        } else if (
            decision == DecisionParams.Decision.UNDISTRIBUTED_TO_NEXT_EPOCH_BPS
        ) {
            undistributedToNextEpochBps = valueBps;
            emit UndistributedSplitUpdated(valueBps);
        } else if (
            decision == DecisionParams.Decision.DAO_TVL_INCENTIVES_SHARE_BPS
        ) {
            cashflowToVotersBpsGov = valueBps;
            emit CashflowToVotersShareUpdated(valueBps);
        } else if (decision == DecisionParams.Decision.DAO_BURN_SHARE_BPS) {
            supplyAdjustmentShareBpsGov = valueBps;
            emit SupplyAdjustmentShareUpdated(valueBps);
        } else if (
            decision == DecisionParams.Decision.DAO_KASPA_CORE_SHARE_BPS
        ) {
            coreFundingShareBpsGov = valueBps;
            emit CoreFundingShareUpdated(valueBps);
        } else if (
            decision ==
            DecisionParams.Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS
        ) {
            milestoneTvlVsVestedBps = valueBps;
            emit MilestoneSplitUpdated(valueBps);
        } else {
            revert StrategyDecisionNotSupported();
        }
    }

    function _validateDecisionValue(
        DecisionParams.Decision decision,
        uint16 value
    ) internal view {
        if (
            decision == DecisionParams.Decision.RESERVED ||
            decision > DecisionParams.Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS
        ) {
            revert StrategyDecisionNotSupported();
        }
        uint32 range = decisionRanges[uint256(decision)];
        uint16 minValue = uint16(range & 0xFFFF);
        uint16 maxValue = uint16(range >> 16);
        if (value < minValue || value > maxValue)
            revert StrategyValueOutOfBounds();
    }

    function getProtocolTVL() external view returns (uint256) {
        return _totalCollateralBase();
    }

    function getProtocolDebt() external view returns (uint256) {
        return _totalDebtBase();
    }

    function isEligibleSupplier(
        address user,
        uint256 epoch
    ) external view returns (bool) {
        VotingSnapshot storage snapshot = votingSnapshots[user][epoch];
        if (snapshot.recorded) {
            if (snapshot.supplierEligibleSince == 0) return false;
            uint16 snapshotUptimeBps = _calculateUptimeBps(
                snapshot.supplierEligibleSince,
                epoch
            );
            return
                snapshotUptimeBps >= supplierUptimeThresholdBps &&
                snapshot.supplierBase >= supplierDepositMinUsd;
        }

        UserEpochState storage state = userEpochState[user];
        uint64 eligibleSince = state.supplierEligibleSince;
        if (eligibleSince == 0) return false;

        uint16 uptimeBps = _calculateUptimeBps(eligibleSince, epoch);
        return
            uptimeBps >= supplierUptimeThresholdBps &&
            state.supplierBase >= supplierDepositMinUsd;
    }

    function isEligibleBorrower(
        address user,
        uint256 epoch
    ) external view returns (bool) {
        VotingSnapshot storage snapshot = votingSnapshots[user][epoch];
        if (snapshot.recorded) {
            if (snapshot.borrowerEligibleSince == 0) return false;
            uint16 snapshotUptimeBps = _calculateUptimeBps(
                snapshot.borrowerEligibleSince,
                epoch
            );
            return
                snapshotUptimeBps >= borrowerUptimeThresholdBps &&
                snapshot.userLtvBps >= borrowerLtvThresholdBps;
        }

        UserEpochState storage state = userEpochState[user];
        uint64 eligibleSince = state.borrowerEligibleSince;
        if (eligibleSince == 0) return false;

        uint16 uptimeBps = _calculateUptimeBps(eligibleSince, epoch);

        IPool pool = IPool(addressesProvider.getPool());
        (, , , , uint256 userLtv, ) = pool.getUserAccountData(user);

        return
            uptimeBps >= borrowerUptimeThresholdBps &&
            userLtv >= borrowerLtvThresholdBps;
    }

    function syncParticipation(
        address account
    ) external override onlyActivityTracker {
        if (account == address(0)) revert StrategyZeroAddress();

        uint256 epoch = governor.currentEpoch();
        UserEpochState storage state = userEpochState[account];
        _finalizeSnapshotsThrough(account, state, epoch);
        _snapshotPositions(account, state);
        cachedTVL = _totalCollateralBase();
        cachedDebt = _totalDebtBase();

        emit ParticipationSynced(
            account,
            epoch,
            state.supplierBase,
            state.borrowerBase
        );
    }

    function syncForVoting(address account) external override {
        if (msg.sender != address(governor)) revert StrategyNotGovernor();
        if (account == address(0)) revert StrategyZeroAddress();

        uint256 epoch = governor.currentEpoch();
        UserEpochState storage state = userEpochState[account];

        _finalizeSnapshotsThrough(account, state, epoch);
        if (epoch != 0) {
            uint256 votingEpoch = epoch - 1;
            if (epochLifetimeVotesSnapshotPlusOne[account][votingEpoch] == 0) {
                epochLifetimeVotesSnapshotPlusOne[account][votingEpoch] =
                    lifetimeVotes[account] +
                    1;
            }
        }

        _updateUserBaseTwab(
            account,
            state.supplierBase,
            state.borrowerBase,
            epoch
        );

        IPool pool = IPool(addressesProvider.getPool());
        (uint256 collateralBase, uint256 debtBase, , , uint256 userLtv, ) = pool
            .getUserAccountData(account);

        state.supplierBase = collateralBase;
        state.borrowerBase = debtBase;
        userLastLtvBps[account] = userLtv;
        state.supplierEligible = collateralBase >= supplierDepositMinUsd;
        state.borrowerEligible =
            debtBase > 0 &&
            userLtv >= borrowerLtvThresholdBps;
        cachedTVL = _totalCollateralBase();
        cachedDebt = _totalDebtBase();

        emit ParticipationSyncedForVoting(
            account,
            epoch,
            collateralBase,
            debtBase
        );
    }

    function resetSupplierEligibility(
        address account
    ) external override onlyActivityTracker {
        userEpochState[account].supplierEligibleSince = 0;
        emit SupplierEligibilityReset(account);
    }

    function resetBorrowerEligibility(
        address account
    ) external override onlyActivityTracker {
        userEpochState[account].borrowerEligibleSince = 0;
        emit BorrowerEligibilityReset(account);
    }

    function _finalizeSnapshotsThrough(
        address account,
        UserEpochState storage state,
        uint256 currentEpoch
    ) internal {
        if (state.epochId >= currentEpoch) {
            return;
        }

        for (uint256 epoch = state.epochId; epoch < currentEpoch; ++epoch) {
            _recordProtocolSnapshot(epoch);
            _recordVotingSnapshot(account, epoch, state);
        }

        state.epochId = currentEpoch;
    }

    function _recordProtocolSnapshot(uint256 epoch) internal {
        ProtocolSnapshot storage snapshot = protocolSnapshots[epoch];
        if (snapshot.recorded) {
            return;
        }

        snapshot.collateralBase = cachedTVL;
        snapshot.debtBase = cachedDebt;
        snapshot.recorded = true;

        emit ProtocolSnapshotRecorded(
            epoch,
            snapshot.collateralBase,
            snapshot.debtBase
        );
    }

    function _recordVotingSnapshot(
        address account,
        uint256 epoch,
        UserEpochState storage state
    ) internal {
        VotingSnapshot storage snapshot = votingSnapshots[account][epoch];
        if (snapshot.recorded) {
            return;
        }

        snapshot.supplierBase = state.supplierBase;
        snapshot.userLtvBps = userLastLtvBps[account];
        snapshot.supplierEligibleSince = state.supplierEligibleSince;
        snapshot.borrowerEligibleSince = state.borrowerEligibleSince;
        snapshot.recorded = true;

        emit VotingSnapshotRecorded(account, epoch, snapshot.supplierBase);
    }

    function _snapshotPositions(
        address account,
        UserEpochState storage state
    ) internal {
        uint256 oldCollateral = state.supplierBase;
        uint256 oldDebt = state.borrowerBase;

        _updateUserBaseTwab(
            account,
            oldCollateral,
            oldDebt,
            governor.currentEpoch()
        );

        IPool pool = IPool(addressesProvider.getPool());
        (uint256 collateralBase, uint256 debtBase, , , uint256 userLtv, ) = pool
            .getUserAccountData(account);
        userLastLtvBps[account] = userLtv;
        _updateSupplierState(state, collateralBase);
        _updateBorrowerState(state, debtBase, userLtv);

        bool significantChange = _isSignificantChange(
            oldCollateral,
            collateralBase
        ) || _isSignificantChange(oldDebt, debtBase);

        if (significantChange) {
            state.lastSyncTimestamp = uint64(block.timestamp);
            emit CooldownReset(account, uint64(block.timestamp));
        } else {

            uint256 deltaBps = 0;
            if (oldCollateral > 0) {
                uint256 delta = collateralBase > oldCollateral
                    ? collateralBase - oldCollateral
                    : oldCollateral - collateralBase;
                deltaBps = (delta * 10000) / oldCollateral;
            }
            emit CooldownSkipped(account, deltaBps);
        }
    }

    function _isSignificantChange(
        uint256 oldVal,
        uint256 newVal
    ) internal pure returns (bool) {
        if (oldVal == 0 && newVal == 0) return false;
        if (oldVal == 0) return newVal > 0;
        if (newVal == 0) return true;

        uint256 delta = newVal > oldVal ? newVal - oldVal : oldVal - newVal;

        return (delta * 10000) / oldVal > COOLDOWN_THRESHOLD_BPS;
    }

    function _updateSupplierState(
        UserEpochState storage state,
        uint256 collateralBase
    ) internal {
        bool isEligible = collateralBase >= supplierDepositMinUsd;
        if (state.supplierEligibleSince == 0 && isEligible) {
            state.supplierEligibleSince = uint64(block.timestamp);
        }
        state.supplierEligible = isEligible;
        state.supplierBase = collateralBase;
    }

    function _updateBorrowerState(
        UserEpochState storage state,
        uint256 debtBase,
        uint256 userLtv
    ) internal {
        bool isEligible = debtBase > 0 && userLtv >= borrowerLtvThresholdBps;
        if (state.borrowerEligibleSince == 0 && isEligible) {
            state.borrowerEligibleSince = uint64(block.timestamp);
        }
        state.borrowerEligible = isEligible;
        state.borrowerBase = debtBase;
    }

    function _calculateUptimeBps(
        uint64 eligibleSince,
        uint256 epochId
    ) internal view returns (uint16) {
        if (eligibleSince == 0) return 0;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        uint256 epochDuration = EpochConfig.DURATION;

        if (eligibleSince >= epochEnd) return 0;

        uint256 effectiveStart = eligibleSince > epochStart
            ? eligibleSince
            : epochStart;

        uint256 effectiveEnd = block.timestamp < epochEnd
            ? block.timestamp
            : epochEnd;

        if (effectiveStart >= effectiveEnd) return 0;

        uint256 eligibleTime = effectiveEnd - effectiveStart;

        if (eligibleTime >= epochDuration) return 10_000;

        return uint16((eligibleTime * 10_000) / epochDuration);
    }

    function refreshReserves() external onlyOwner {
        _initReserves();
    }

    function setReserveList(address[] calldata reserves) external onlyOwner {
        reserveList = reserves;
        reserveCount = reserves.length;
        emit ReservesRefreshed(reserves);
    }

    function _initReserves() internal {
        IPool pool = IPool(addressesProvider.getPool());
        reserveList = pool.getReservesList();
        reserveCount = reserveList.length;
        emit ReservesRefreshed(reserveList);
    }

    function _totalCollateralBase() internal view returns (uint256 total) {
        address[] memory reserves = reserveList;
        if (reserves.length == 0) {
            return 0;
        }

        address sentinel = addressesProvider.getPriceOracleSentinel();
        if (
            sentinel != address(0) &&
            !IPriceOracleSentinel(sentinel).isBorrowAllowed()
        ) {
            revert StrategyOracleSentinelCheckFailed();
        }

        IAaveOracle oracle = _currentPriceOracle();
        AaveProtocolDataProvider reserveDataProvider = _currentDataProvider();
        for (uint256 i; i < reserves.length; ++i) {
            (address aToken, , ) = reserveDataProvider
                .getReserveTokensAddresses(reserves[i]);
            uint256 supply = IERC20Detailed(aToken).totalSupply();
            if (supply == 0) continue;
            uint256 price = oracle.getAssetPrice(reserves[i]);
            uint8 decimals = IERC20Detailed(reserves[i]).decimals();
            total += (supply * price) / (10 ** decimals);
        }
    }

    function _totalDebtBase() internal view returns (uint256 total) {
        address[] memory reserves = reserveList;
        if (reserves.length == 0) {
            return 0;
        }

        address sentinel = addressesProvider.getPriceOracleSentinel();
        if (
            sentinel != address(0) &&
            !IPriceOracleSentinel(sentinel).isBorrowAllowed()
        ) {
            revert StrategyOracleSentinelCheckFailed();
        }

        IAaveOracle oracle = _currentPriceOracle();
        AaveProtocolDataProvider reserveDataProvider = _currentDataProvider();
        for (uint256 i; i < reserves.length; ++i) {
            (, , address variableDebtToken) = reserveDataProvider
                .getReserveTokensAddresses(reserves[i]);
            uint256 debt = IERC20Detailed(variableDebtToken).totalSupply();
            if (debt == 0) continue;
            uint256 price = oracle.getAssetPrice(reserves[i]);
            uint8 decimals = IERC20Detailed(reserves[i]).decimals();
            total += (debt * price) / (10 ** decimals);
        }
    }

    function _currentPriceOracle() internal view returns (IAaveOracle) {
        address oracle = addressesProvider.getPriceOracle();
        if (oracle == address(0)) revert StrategyZeroAddress();
        return IAaveOracle(oracle);
    }

    function _currentDataProvider()
        internal
        view
        returns (AaveProtocolDataProvider)
    {
        address reserveDataProvider = addressesProvider.getPoolDataProvider();
        if (reserveDataProvider == address(0)) revert StrategyZeroAddress();
        return AaveProtocolDataProvider(reserveDataProvider);
    }
}
