// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IKaskadActivityTracker {
    struct UserRewards {
        uint64 lastClaimedEpoch;
        uint128 userIndex;
        bool initialized;
    }

    event EpochClosed(
        address indexed user,
        address indexed asset,
        address indexed reward,
        uint256 epochId,
        uint256 rewards,
        bool eligible
    );

    event EpochIndexSnapshot(address indexed asset, address indexed reward, uint256 indexed epochId, uint256 index);

    event EligibilityFinalized(address indexed user, address indexed asset, uint64 eligibleSince, bool isSupplier);

    event RewardActivationRegistered(
        address indexed asset, address indexed reward, uint256 indexed activationEpoch, uint256 activationIndex
    );

    error ZeroAddress();

    function closeUserEpochs(address[] calldata assets, address user) external;

    function handleAction(address asset, address user, uint256 totalSupply, uint256 userBalance) external;

    function snapshotPreviousEpochs() external;

    function registerRewardActivation(address asset, address reward, uint256 activationEpoch, uint256 activationIndex)
        external;

    function epochIndexSnapshot(address asset, address reward, uint256 epochId) external view returns (uint256);
}
