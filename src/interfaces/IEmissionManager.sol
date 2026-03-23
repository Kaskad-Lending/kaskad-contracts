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
        address[] assets,
        uint88 emissionPerSecond,
        uint32 distributionEnd
    );

    event GrowthPoolBoostApplied(
        uint256 indexed epoch,
        uint256 amount,
        uint88 additionalRate
    );

    function maybeDistributeEpoch(
        uint256 epoch
    ) external returns (bool distributed);

    function configureAssets(address[] calldata assets) external;

    function notifyGrowthPoolReward(uint256 amount) external;

    function isEpochDistributed(uint256 epoch) external view returns (bool);

    function emissionSplitBps() external view returns (uint16);
}
