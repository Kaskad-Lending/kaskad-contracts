// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IDecisionExecutor} from "./IDecisionExecutor.sol";
interface IKaskadStrategy is IDecisionExecutor {
    struct UserEpochState {
        uint256 epochId;
        uint256 supplierBase;
        uint256 borrowerBase;
        // Timestamps - when user became eligible (0 = not eligible)
        uint64 supplierEligibleSince;
        uint64 borrowerEligibleSince;
        // Current eligibility flags (for voting weight)
        bool supplierEligible;
        bool borrowerEligible;
    }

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

    function votingWeight(address account) external view returns (uint256);

    function notifyVote(address account) external;

    function getUserEpochState(
        address user
    ) external view returns (UserEpochState memory);

    function isEligibleSupplier(
        address user,
        uint256 epoch
    ) external view returns (bool);

    function isEligibleBorrower(
        address user,
        uint256 epoch
    ) external view returns (bool);

    function emissionSplitBps() external view returns (uint16);

    function cashflowToVotersBpsGov() external view returns (uint16);

    function supplyAdjustmentShareBpsGov() external view returns (uint16);

    function coreFundingShareBpsGov() external view returns (uint16);

    function milestoneTvlVsVestedBps() external view returns (uint16);

    function undistributedToNextEpochBps() external view returns (uint16);

    function syncParticipation(address user) external;

    function getProtocolTVL() external view returns (uint256);

    /// @notice Get the timestamp when user became supplier-eligible
    function getSupplierEligibleSince(address user) external view returns (uint64);

    /// @notice Get the timestamp when user became borrower-eligible
    function getBorrowerEligibleSince(address user) external view returns (uint64);

    /// @notice Get uptime thresholds for suppliers and borrowers
    function getUptimeThresholds() external view returns (uint16 supplier, uint16 borrower);
}
