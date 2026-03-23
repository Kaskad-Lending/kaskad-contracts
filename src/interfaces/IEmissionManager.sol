// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IEmissionManager {
    error ZeroAddress();
    error InvalidSplit();
    error Unauthorized();

    event EpochEmissionDistributed(
        uint256 indexed epoch,
        uint256 supplierAmount,
        uint256 borrowerAmount
    );

    event RewardsConfigured(
        address[] supplierAssets,
        address[] borrowerAssets,
        uint88 supplierRate,
        uint88 borrowerRate,
        uint32 distributionEnd
    );

    event EmissionRateUpdated(
        uint256 indexed epoch,
        uint256 baseEmission,
        uint256 rollover,
        uint88 newRate
    );

    event GrowthPoolBoostApplied(
        uint256 indexed epoch,
        uint256 amount,
        uint88 additionalRate
    );

    function maybeDistributeEpoch(
        uint256 epoch
    ) external returns (bool distributed);

    function updateEmissionWithRollover(
        uint256 epoch,
        uint256 rolloverAmount
    ) external;

    function configureAssets(
        address[] calldata supplierAssets,
        address[] calldata borrowerAssets
    ) external;

    function notifyGrowthPoolReward(uint256 amount) external;

    function isEpochDistributed(uint256 epoch) external view returns (bool);

    function emissionSplitBps() external view returns (uint16);
}
