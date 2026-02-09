// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {DecisionParams} from "../utils/DecisionParams.sol";

interface IKaskadStrategy {
    struct UserEpochState {
        uint256 epochId;
        uint256 supplierBase;
        uint256 borrowerBase;
        uint64 supplierEligibleSince;
        uint64 borrowerEligibleSince;
        uint64 lastSyncTimestamp;
        bool supplierEligible;
        bool borrowerEligible;
    }

    // --- Mutative ---
    function applyDecision(
        DecisionParams.Decision decision,
        uint16 valueBps
    ) external;

    function syncParticipation(address user) external;

    function syncForVoting(address account) external;

    function notifyVote(address account) external;

    function resetSupplierEligibility(address account) external;

    function resetBorrowerEligibility(address account) external;

    function setActivityTracker(address tracker) external;

    // --- View (non-trivial / wraps internal logic) ---
    function votingWeight(address account) external view returns (uint256);

    function isEligibleSupplier(
        address user,
        uint256 epoch
    ) external view returns (bool);

    function isEligibleBorrower(
        address user,
        uint256 epoch
    ) external view returns (bool);

    function getProtocolTVL() external view returns (uint256);

    // --- Public state auto-getters (for callsite reference) ---
    function userEpochState(
        address user
    )
        external
        view
        returns (
            uint256 epochId,
            uint256 supplierBase,
            uint256 borrowerBase,
            uint64 supplierEligibleSince,
            uint64 borrowerEligibleSince,
            uint64 lastSyncTimestamp,
            bool supplierEligible,
            bool borrowerEligible
        );

    function emissionSplitBps() external view returns (uint16);

    function cashflowToVotersBpsGov() external view returns (uint16);

    function supplyAdjustmentShareBpsGov() external view returns (uint16);

    function coreFundingShareBpsGov() external view returns (uint16);

    function milestoneTvlVsVestedBps() external view returns (uint16);

    function undistributedToNextEpochBps() external view returns (uint16);

    function supplierUptimeThresholdBps() external view returns (uint16);

    function borrowerUptimeThresholdBps() external view returns (uint16);

    function cachedTVL() external view returns (uint256);

    function supplierDepositMinUsd() external view returns (uint256);
}
