// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

abstract contract DecisionParams {
    enum Decision {
        RESERVED,
        TVL_MIN_SUPPLY_USD,
        TVL_MIN_SUPPLY_UPTIME_BPS,
        BORROWER_MIN_LTV_BPS,
        BORROWER_MIN_UPTIME_BPS,
        EMISSION_SUPPLIERS_SHARE_BPS,
        UNDISTRIBUTED_TO_NEXT_EPOCH_BPS,
        DAO_TVL_INCENTIVES_SHARE_BPS,
        DAO_BURN_SHARE_BPS,
        DAO_KASPA_CORE_SHARE_BPS,
        MILESTONE_TVL_VS_VESTED_SHARE_BPS
    }

    // TVL Participant Thresholds (USD value, 18 decimals, but values are in basis points or direct USD, depending on frontend/backend expectation)
    uint16 constant TVL_MIN_SUPPLY_USD_MIN = 85; // $85, -15% from base 100
    uint16 constant TVL_MIN_SUPPLY_USD_BASE = 100; // $100, default
    uint16 constant TVL_MIN_SUPPLY_USD_MAX = 115; // $115, +15% from base 100

    // TVL Supply Uptime (basis points, 1e4 = 100%)
    uint16 constant TVL_MIN_SUPPLY_UPTIME_BPS_MIN = 8750; // 87.5%
    uint16 constant TVL_MIN_SUPPLY_UPTIME_BPS_BASE = 9000; // 90%, default
    uint16 constant TVL_MIN_SUPPLY_UPTIME_BPS_MAX = 9250; // 92.5%

    // Borrower Incentive: Minimum LTV for extra incentive (basis points)
    // Whitepaper: "adjustable ±5%, but never below 15%"
    uint16 constant BORROWER_MIN_LTV_BPS_MIN = 1500; // 15%, floor (cannot go below)
    uint16 constant BORROWER_MIN_LTV_BPS_BASE = 1500; // 15%, default
    uint16 constant BORROWER_MIN_LTV_BPS_MAX = 2000; // 20%, +5% from base

    // Borrower Incentive: Minimum borrowing uptime during epoch (basis points)
    uint16 constant BORROWER_MIN_UPTIME_BPS_MIN = 5000; // 50%
    uint16 constant BORROWER_MIN_UPTIME_BPS_BASE = 5000; // 50%, default
    uint16 constant BORROWER_MIN_UPTIME_BPS_MAX = 5500; // 55%

    // Monthly KSKD Emissions: Supplier vs Borrower split (basis points)
    uint16 constant EMISSION_SUPPLIERS_SHARE_BPS_MIN = 4000; // 40%
    uint16 constant EMISSION_SUPPLIERS_SHARE_BPS_BASE = 4000; // 40%, default (implied)
    uint16 constant EMISSION_SUPPLIERS_SHARE_BPS_MAX = 6000; // 60%

    // Recycling Undistributed Borrower Emissions: (to next epoch/burn split, BPS)
    uint16 constant UNDISTRIBUTED_TO_NEXT_EPOCH_BPS_MIN = 3500; // 35%
    uint16 constant UNDISTRIBUTED_TO_NEXT_EPOCH_BPS_MAX = 6500; // 65%

    // DAO Treasury Split: TVL Incentives share (basis points)
    uint16 constant DAO_TVL_INCENTIVES_SHARE_BPS_MIN = 5000; // 50%
    uint16 constant DAO_TVL_INCENTIVES_SHARE_BPS_MAX = 8000; // 80%

    // DAO Treasury Split: Burn share (basis points)
    uint16 constant DAO_BURN_SHARE_BPS_MIN = 1500; // 15%
    uint16 constant DAO_BURN_SHARE_BPS_MAX = 2000; // 20%

    // DAO Treasury Split: Kaspa Core Funding share (basis points)
    uint16 constant DAO_KASPA_CORE_SHARE_BPS_MIN = 500; // 5%
    uint16 constant DAO_KASPA_CORE_SHARE_BPS_MAX = 750; // 7.5%

    // Milestone Budget Split: TVL Participants vs Vested KSKD Holders (basis points)
    uint16 constant MILESTONE_TVL_VS_VESTED_SHARE_BPS_MIN = 3500; // 35%
    uint16 constant MILESTONE_TVL_VS_VESTED_SHARE_BPS_MAX = 6500; // 65%

    // ============ Packed Range Values (MIN in lower 16 bits, MAX in upper 16 bits) ============
    uint32 constant TVL_MIN_SUPPLY_USD_RANGE =
        (uint32(TVL_MIN_SUPPLY_USD_MAX) << 16) | TVL_MIN_SUPPLY_USD_MIN;

    uint32 constant TVL_MIN_SUPPLY_UPTIME_BPS_RANGE =
        (uint32(TVL_MIN_SUPPLY_UPTIME_BPS_MAX) << 16) | TVL_MIN_SUPPLY_UPTIME_BPS_MIN;

    uint32 constant BORROWER_MIN_LTV_BPS_RANGE =
        (uint32(BORROWER_MIN_LTV_BPS_MAX) << 16) | BORROWER_MIN_LTV_BPS_MIN;

    uint32 constant BORROWER_MIN_UPTIME_BPS_RANGE =
        (uint32(BORROWER_MIN_UPTIME_BPS_MAX) << 16) | BORROWER_MIN_UPTIME_BPS_MIN;

    uint32 constant EMISSION_SUPPLIERS_SHARE_BPS_RANGE =
        (uint32(EMISSION_SUPPLIERS_SHARE_BPS_MAX) << 16) | EMISSION_SUPPLIERS_SHARE_BPS_MIN;

    uint32 constant UNDISTRIBUTED_TO_NEXT_EPOCH_BPS_RANGE =
        (uint32(UNDISTRIBUTED_TO_NEXT_EPOCH_BPS_MAX) << 16) | UNDISTRIBUTED_TO_NEXT_EPOCH_BPS_MIN;

    uint32 constant DAO_TVL_INCENTIVES_SHARE_BPS_RANGE =
        (uint32(DAO_TVL_INCENTIVES_SHARE_BPS_MAX) << 16) | DAO_TVL_INCENTIVES_SHARE_BPS_MIN;

    uint32 constant DAO_BURN_SHARE_BPS_RANGE =
        (uint32(DAO_BURN_SHARE_BPS_MAX) << 16) | DAO_BURN_SHARE_BPS_MIN;

    uint32 constant DAO_KASPA_CORE_SHARE_BPS_RANGE =
        (uint32(DAO_KASPA_CORE_SHARE_BPS_MAX) << 16) | DAO_KASPA_CORE_SHARE_BPS_MIN;

    uint32 constant MILESTONE_TVL_VS_VESTED_SHARE_BPS_RANGE =
        (uint32(MILESTONE_TVL_VS_VESTED_SHARE_BPS_MAX) << 16) | MILESTONE_TVL_VS_VESTED_SHARE_BPS_MIN;

    uint32[11] public decisionRanges;

    constructor() {
        decisionRanges[
            uint256(Decision.TVL_MIN_SUPPLY_USD)
        ] = TVL_MIN_SUPPLY_USD_RANGE;
        decisionRanges[
            uint256(Decision.TVL_MIN_SUPPLY_UPTIME_BPS)
        ] = TVL_MIN_SUPPLY_UPTIME_BPS_RANGE;
        decisionRanges[
            uint256(Decision.BORROWER_MIN_LTV_BPS)
        ] = BORROWER_MIN_LTV_BPS_RANGE;
        decisionRanges[
            uint256(Decision.BORROWER_MIN_UPTIME_BPS)
        ] = BORROWER_MIN_UPTIME_BPS_RANGE;
        decisionRanges[
            uint256(Decision.EMISSION_SUPPLIERS_SHARE_BPS)
        ] = EMISSION_SUPPLIERS_SHARE_BPS_RANGE;
        decisionRanges[
            uint256(Decision.UNDISTRIBUTED_TO_NEXT_EPOCH_BPS)
        ] = UNDISTRIBUTED_TO_NEXT_EPOCH_BPS_RANGE;
        decisionRanges[
            uint256(Decision.DAO_TVL_INCENTIVES_SHARE_BPS)
        ] = DAO_TVL_INCENTIVES_SHARE_BPS_RANGE;
        decisionRanges[
            uint256(Decision.DAO_BURN_SHARE_BPS)
        ] = DAO_BURN_SHARE_BPS_RANGE;
        decisionRanges[
            uint256(Decision.DAO_KASPA_CORE_SHARE_BPS)
        ] = DAO_KASPA_CORE_SHARE_BPS_RANGE;
        decisionRanges[
            uint256(Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS)
        ] = MILESTONE_TVL_VS_VESTED_SHARE_BPS_RANGE;
    }
}
