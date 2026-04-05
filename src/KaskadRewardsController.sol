// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {
    RewardsDistributor
} from "@aave-v3-origin/src/contracts/rewards/RewardsDistributor.sol";
import {
    IRewardsController
} from "@aave-v3-origin/src/contracts/rewards/interfaces/IRewardsController.sol";
import {
    RewardsDataTypes
} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {
    IAaveOracle
} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {
    IScaledBalanceToken
} from "@aave-v3-origin/src/contracts/interfaces/IScaledBalanceToken.sol";
import {IKaskadActivityTracker} from "./interfaces/IKaskadActivityTracker.sol";
import {IKaskadStrategy} from "./interfaces/IKaskadStrategy.sol";
import {IEmissionManager} from "./interfaces/IEmissionManager.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    ReentrancyGuard
} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {
    Initializable
} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {EpochConfig} from "./config/kaskad/EpochConfig.sol";

interface IBurnable {
    function burn(uint256 amount) external;
}
import {
    ITransferStrategyBase
} from "@aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {
    AggregatorInterface
} from "@aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";
import {Errors} from "./utils/Errors.sol";

contract KaskadRewardsController is
    Initializable,
    RewardsDistributor,
    IRewardsController,
    ReentrancyGuard,
    Pausable,
    Errors,
    EpochConfig
{
    using SafeERC20 for IERC20;

    IAaveOracle public immutable ORACLE;
    IKaskadStrategy public immutable STRATEGY;
    IBurnable public immutable KSKD_TOKEN;
    address public immutable PAUSER;

    IKaskadActivityTracker public activityTracker;

    // epoch => reward => undistributed amount
    mapping(uint256 => mapping(address => uint256))
        public undistributedPerEpoch;

    // FIX #35: Delta-based recycling — tracks how much has been processed (replaces bool epochRecycled)
    mapping(uint256 => mapping(address => uint256))
        public recycledAmountPerEpoch;

    // epoch => reward => recycled amount (rollover to next epoch)
    mapping(uint256 => mapping(address => uint256)) public recycledForEpoch;

    // epoch => whether rollover has been applied to emissionPerSecond
    mapping(uint256 => bool) public rolloverApplied;

    event UndistributedAccumulated(
        uint256 indexed epoch,
        address indexed reward,
        uint256 amount
    );
    event UndistributedRecycled(
        uint256 indexed epoch,
        address indexed reward,
        uint256 toNextEpoch,
        uint256 toBurn
    );

    error EpochNotFinished();
    error NothingToRecycle();

    mapping(address => address) internal _underlyingByAToken;

    event ActivityTrackerSet(address indexed tracker);

    error OracleZeroAddress();
    error ActivityTrackerUnauthorized();
    error ActivityTrackerZeroAddress();
    error EmissionAdminUnauthorized();

    modifier onlyActivityTracker() {
        if (msg.sender != address(activityTracker)) {
            revert ActivityTrackerUnauthorized();
        }
        _;
    }

    modifier onlyEmissionAdmin() {
        if (msg.sender != EMISSION_MANAGER) {
            revert EmissionAdminUnauthorized();
        }
        _;
    }

    modifier canPause() {
        if (msg.sender != PAUSER) {
            revert EmissionAdminUnauthorized();
        }
        _;
    }

    constructor(
        address emissionManager,
        address oracle,
        address strategy,
        address kskdToken,
        uint256 epochStartTimestamp,
        address pauser
    ) RewardsDistributor(emissionManager) EpochConfig(epochStartTimestamp) {
        if (oracle == address(0)) revert OracleZeroAddress();
        if (strategy == address(0)) revert OracleZeroAddress();
        if (kskdToken == address(0)) revert OracleZeroAddress();
        ORACLE = IAaveOracle(oracle);
        STRATEGY = IKaskadStrategy(strategy);
        KSKD_TOKEN = IBurnable(kskdToken);
        PAUSER = pauser;
    }

    /// @notice Initialize with activity tracker (one-time)
    function initialize(address tracker) external initializer {
        if (tracker == address(0)) {
            revert ActivityTrackerZeroAddress();
        }
        activityTracker = IKaskadActivityTracker(tracker);
        emit ActivityTrackerSet(tracker);
    }

    /// @notice Auto-distribute epoch emission if needed and recycle previous epoch
    /// @dev Called before claims to ensure rewards are funded
    function _maybeDistributePreviousEpoch() internal {
        uint256 currentEpoch = current();
        if (currentEpoch == 0) return;

        uint256 prevEpoch = currentEpoch - 1;

        // Auto-recycle previous epoch's undistributed (delta-based, idempotent)
        _autoRecycleEpoch(prevEpoch);

        IEmissionManager(EMISSION_MANAGER).maybeDistributeEpoch(prevEpoch);

        // Update emission rate with rollover from recycled amounts
        _updateEmissionRate(currentEpoch);
    }

    /// @notice FIX #35: Delta-based recycling — processes only new undistributed since last call
    /// @param epoch The epoch to recycle
    function _autoRecycleEpoch(uint256 epoch) internal {
        address reward = address(KSKD_TOKEN);

        uint256 undistributed = undistributedPerEpoch[epoch][reward];
        uint256 alreadyRecycled = recycledAmountPerEpoch[epoch][reward];
        if (undistributed <= alreadyRecycled) return; // nothing new to process

        uint256 delta = undistributed - alreadyRecycled;
        recycledAmountPerEpoch[epoch][reward] = undistributed;

        uint16 toNextEpochBps = STRATEGY.undistributedToNextEpochBps();
        uint256 toNextEpoch = (delta * toNextEpochBps) / 10000;
        uint256 toBurn = delta - toNextEpoch;

        if (toNextEpoch > 0) {
            recycledForEpoch[epoch + 1][reward] += toNextEpoch;
        }

        // Burn the rest
        if (toBurn > 0) {
            KSKD_TOKEN.burn(toBurn);
        }

        emit UndistributedRecycled(epoch, reward, toNextEpoch, toBurn);
    }

    /// @notice Recalculate emissionPerSecond including rollover from previous epoch
    /// @dev Uses Aave's setEmissionPerSecond. Rollover from epoch N-1 applied to epoch N.
    function _updateEmissionRate(uint256 currentEpoch) internal {
        if (currentEpoch == 0) return;

        uint256 targetEpoch = currentEpoch;
        address reward = address(KSKD_TOKEN);
        uint256 rollover = recycledForEpoch[targetEpoch][reward];

        if (rollover == 0) return;
        if (rolloverApplied[targetEpoch]) return;
        rolloverApplied[targetEpoch] = true;

        IEmissionManager(EMISSION_MANAGER).updateEmissionWithRollover(
            targetEpoch,
            rollover
        );
    }

    function getAssetAvailableRewardsCount(
        address asset
    ) external view returns (uint256) {
        return _assets[asset].availableRewardsCount;
    }

    function getAssetReward(
        address asset,
        uint256 index
    ) external view returns (address) {
        if (index >= _assets[asset].availableRewardsCount) {
            return address(0);
        }
        return _assets[asset].availableRewards[uint128(index)];
    }

    /// @notice Get the stored reward index for an asset/reward pair (may be stale)
    /// @param asset The asset address (aToken or debtToken)
    /// @param reward The reward token address
    /// @return The stored global reward index
    function getRewardIndex(
        address asset,
        address reward
    ) external view returns (uint256) {
        return _assets[asset].rewards[reward].index;
    }

    /// @notice FIX Issue #26: Get the CURRENT reward index including pending emissions
    /// @dev Calculates the real-time index without updating storage.
    ///      Uses point-in-time totalSupply for computation — this is safe because
    ///      this function is only used to set the starting userIndex for NEW users,
    ///      not to compute reward amounts. TWAB-based reward calculations in
    ///      _processEpochsForReward remain unchanged.
    function getCurrentRewardIndex(
        address asset,
        address reward
    ) external view returns (uint256) {
        RewardsDataTypes.RewardData storage rewardData = _assets[asset].rewards[
            reward
        ];
        uint256 totalSupply = IScaledBalanceToken(asset).scaledTotalSupply();
        uint256 assetUnit = 10 ** _assets[asset].decimals;
        (, uint256 freshIndex) = _getAssetIndex(
            rewardData,
            totalSupply,
            assetUnit
        );
        return freshIndex;
    }

    /// @notice Get the list of all configured assets
    /// @return Array of asset addresses (aTokens and debtTokens)
    function getAssetsList() external view returns (address[] memory) {
        return _assetsList;
    }

    // ============ Kaskad View Functions (return only accrued, no pending) ============

    /// @notice Get all claimable rewards for user - returns only accrued rewards
    /// @dev Use this instead of getAllUserRewards() which includes stale pending calculations
    ///      Our system uses lazy calculation via ActivityTracker
    /// @param assets List of assets to check
    /// @param user The user address
    /// @return rewardsList Array of reward token addresses
    /// @return claimableAmounts Array of claimable amounts (only accrued)
    function getClaimableRewards(
        address[] calldata assets,
        address user
    )
        external
        view
        returns (
            address[] memory rewardsList,
            uint256[] memory claimableAmounts
        )
    {
        uint256 rewardsListLength = _rewardsList.length;
        rewardsList = new address[](rewardsListLength);
        claimableAmounts = new uint256[](rewardsListLength);

        for (uint256 i = 0; i < assets.length; i++) {
            address asset = assets[i];
            for (uint256 r = 0; r < rewardsListLength; r++) {
                if (rewardsList[r] == address(0)) {
                    rewardsList[r] = _rewardsList[r];
                }
                claimableAmounts[r] += _assets[asset]
                    .rewards[rewardsList[r]]
                    .usersData[user]
                    .accrued;
            }
        }
        return (rewardsList, claimableAmounts);
    }

    /// @notice Get claimable amount for specific reward token
    /// @param assets List of assets to check
    /// @param user The user address
    /// @param reward The reward token address
    /// @return Total claimable amount (only accrued)
    function getClaimableReward(
        address[] calldata assets,
        address user,
        address reward
    ) external view returns (uint256) {
        uint256 totalAccrued;
        for (uint256 i = 0; i < assets.length; i++) {
            totalAccrued += _assets[assets[i]]
                .rewards[reward]
                .usersData[user]
                .accrued;
        }
        return totalAccrued;
    }

    function recordAccruedReward(
        address user,
        address asset,
        address reward,
        uint256 amount
    ) external onlyActivityTracker {
        if (amount == 0) {
            return;
        }

        RewardsDataTypes.RewardData storage rewardData = _assets[asset].rewards[
            reward
        ];

        uint256 oldAccrued = rewardData.usersData[user].accrued;
        uint256 newAccrued = oldAccrued + amount;

        rewardData.usersData[user].accrued = SafeCast.toUint128(newAccrued);
    }

    /// @notice Record undistributed rewards for an epoch (called by ActivityTracker)
    function recordUndistributed(
        uint256 epoch,
        address reward,
        uint256 amount
    ) external onlyActivityTracker {
        if (amount == 0) return;
        undistributedPerEpoch[epoch][reward] += amount;
        emit UndistributedAccumulated(epoch, reward, amount);
    }

    /// @notice Recycle undistributed rewards from a finished epoch
    /// @param epoch The epoch to recycle
    /// @param reward The reward token address
    /// @dev Permissionless - anyone can call after epoch ends
    ///      Split: UNDISTRIBUTED_TO_NEXT_EPOCH_BPS to next epoch, rest to burn
    /// @notice FIX #35: Delta-based manual recycling — permissionless, handles late undistributed
    function recycleUndistributed(
        uint256 epoch,
        address reward
    ) external nonReentrant {
        if (epoch >= current()) revert EpochNotFinished();

        uint256 undistributed = undistributedPerEpoch[epoch][reward];
        uint256 alreadyRecycled = recycledAmountPerEpoch[epoch][reward];
        if (undistributed <= alreadyRecycled) revert NothingToRecycle();

        uint256 delta = undistributed - alreadyRecycled;
        recycledAmountPerEpoch[epoch][reward] = undistributed;

        uint16 toNextEpochBps = STRATEGY.undistributedToNextEpochBps();
        uint256 toNextEpoch = (delta * toNextEpochBps) / 10000;
        uint256 toBurn = delta - toNextEpoch;

        if (toNextEpoch > 0) {
            recycledForEpoch[epoch + 1][reward] += toNextEpoch;
        }

        if (toBurn > 0) {
            KSKD_TOKEN.burn(toBurn);
        }

        emit UndistributedRecycled(epoch, reward, toNextEpoch, toBurn);
    }

    /// @notice Get recycled amount for an epoch and reward
    function getRecycledForEpoch(
        uint256 epoch,
        address reward
    ) external view returns (uint256) {
        return recycledForEpoch[epoch][reward];
    }

    /// @notice Get undistributed amount for an epoch and reward
    function getUndistributed(
        uint256 epoch,
        address reward
    ) external view returns (uint256) {
        return undistributedPerEpoch[epoch][reward];
    }

    /// @notice FIX Issue #28: Epoch-boundary-aware index update
    /// @param epochEndTimestamp The end timestamp of the epoch being snapshotted.
    ///        If non-zero and block.timestamp > epochEndTimestamp, computes index
    ///        only up to epochEndTimestamp and clamps lastUpdateTimestamp there.
    ///        Pass 0 for standard (unclamped) behavior.
    function updateRewardIndexForTracker(
        address asset,
        address reward,
        uint256 totalSupply,
        uint256 epochEndTimestamp
    ) external onlyActivityTracker returns (uint256) {
        RewardsDataTypes.RewardData storage rewardData = _assets[asset].rewards[
            reward
        ];

        uint256 assetUnit = 10 ** _assets[asset].decimals;

        uint256 oldLastUpdate = rewardData.lastUpdateTimestamp;

        // If no epoch clamping needed, use standard Aave logic.
        // Note: we use strict > for oldLastUpdate check. When oldLastUpdate == epochEndTimestamp,
        // the clamped path is a safe no-op (timeDelta=0). Using >= would let the standard path
        // advance lastUpdateTimestamp to block.timestamp on a duplicate snapshot call.
        if (
            epochEndTimestamp == 0 ||
            oldLastUpdate > epochEndTimestamp ||
            block.timestamp <= epochEndTimestamp
        ) {
            (uint256 newIndex, ) = _updateRewardData(
                rewardData,
                totalSupply,
                assetUnit
            );
            return newIndex;
        }

        // ---- Epoch-boundary clamped update ----
        uint256 oldIndex = rewardData.index;
        uint256 emissionPerSecond = rewardData.emissionPerSecond;
        uint256 distributionEnd = rewardData.distributionEnd;

        // Clamp to min(epochEndTimestamp, distributionEnd)
        uint256 clampedTs = epochEndTimestamp > distributionEnd
            ? distributionEnd
            : epochEndTimestamp;

        if (
            clampedTs > oldLastUpdate &&
            totalSupply > 0 &&
            emissionPerSecond > 0
        ) {
            uint256 timeDelta = clampedTs - oldLastUpdate;
            uint256 firstTerm = emissionPerSecond * timeDelta * assetUnit;
            assembly {
                firstTerm := div(firstTerm, totalSupply)
            }
            uint256 newIndex = firstTerm + oldIndex;
            require(newIndex <= type(uint104).max, "INDEX_OVERFLOW");

            rewardData.index = uint104(newIndex);
            rewardData.lastUpdateTimestamp = uint32(clampedTs);
            return newIndex;
        }

        // No emissions to add, but still advance timestamp to epoch boundary
        rewardData.lastUpdateTimestamp = uint32(clampedTs);
        return oldIndex;
    }

    function claimRewards(
        address[] calldata assets,
        uint256 amount,
        address to,
        address reward
    ) external override whenNotPaused returns (uint256) {
        if (to == address(0)) revert InvalidToAddress();
        _maybeDistributePreviousEpoch();
        if (address(activityTracker) != address(0)) {
            activityTracker.closeUserEpochs(assets, msg.sender);
        }
        return
            _claimRewards(assets, amount, msg.sender, msg.sender, to, reward);
    }

    function claimRewardsToSelf(
        address[] calldata assets,
        uint256 amount,
        address reward
    ) external override whenNotPaused returns (uint256) {
        _maybeDistributePreviousEpoch();
        if (address(activityTracker) != address(0)) {
            activityTracker.closeUserEpochs(assets, msg.sender);
        }
        return
            _claimRewards(
                assets,
                amount,
                msg.sender,
                msg.sender,
                msg.sender,
                reward
            );
    }

    function claimAllRewards(
        address[] calldata assets,
        address to
    )
        external
        override
        whenNotPaused
        returns (address[] memory, uint256[] memory)
    {
        if (to == address(0)) revert InvalidToAddress();
        _maybeDistributePreviousEpoch();
        if (address(activityTracker) != address(0)) {
            activityTracker.closeUserEpochs(assets, msg.sender);
        }
        return _claimAllRewards(assets, msg.sender, msg.sender, to);
    }

    function claimAllRewardsToSelf(
        address[] calldata assets
    )
        external
        override
        whenNotPaused
        returns (address[] memory, uint256[] memory)
    {
        _maybeDistributePreviousEpoch();
        if (address(activityTracker) != address(0)) {
            activityTracker.closeUserEpochs(assets, msg.sender);
        }
        return _claimAllRewards(assets, msg.sender, msg.sender, msg.sender);
    }

    function _claimRewards(
        address[] calldata assets,
        uint256 amount,
        address claimer,
        address user,
        address to,
        address reward
    ) internal returns (uint256) {
        if (amount == 0) {
            return 0;
        }

        bool claimAll = amount == type(uint256).max;
        uint256 remaining = claimAll ? 0 : amount;
        uint256 totalClaimed;

        for (uint256 i = 0; i < assets.length; i++) {
            if (!claimAll && remaining == 0) {
                break;
            }

            address asset = assets[i];
            RewardsDataTypes.RewardData storage rewardData = _assets[asset]
                .rewards[reward];

            uint256 accrued = rewardData.usersData[user].accrued;
            if (accrued == 0) {
                continue;
            }
            uint256 toClaim = accrued;
            if (!claimAll && toClaim > remaining) {
                toClaim = remaining;
            }

            if (toClaim == 0) {
                continue;
            }

            rewardData.usersData[user].accrued = uint128(accrued - toClaim);
            totalClaimed += toClaim;
            if (!claimAll) {
                remaining -= toClaim;
            }
        }

        if (totalClaimed == 0) {
            return 0;
        }
        _transferRewards(to, reward, totalClaimed);
        emit RewardsClaimed(user, reward, to, claimer, totalClaimed);
        return totalClaimed;
    }

    function _claimAllRewards(
        address[] calldata assets,
        address claimer,
        address user,
        address to
    )
        internal
        returns (address[] memory rewardsList, uint256[] memory claimedAmounts)
    {
        uint256 rewardsListLength = _rewardsList.length;
        rewardsList = new address[](rewardsListLength);
        claimedAmounts = new uint256[](rewardsListLength);

        for (uint256 i = 0; i < assets.length; i++) {
            address asset = assets[i];
            for (uint256 j = 0; j < rewardsListLength; j++) {
                address reward = _rewardsList[j];
                if (rewardsList[j] == address(0)) {
                    rewardsList[j] = reward;
                }
                RewardsDataTypes.RewardData storage rewardData = _assets[asset]
                    .rewards[reward];
                uint256 accrued = rewardData.usersData[user].accrued;
                if (accrued == 0) {
                    continue;
                }
                claimedAmounts[j] += accrued;
                rewardData.usersData[user].accrued = 0;
            }
        }
        for (uint256 i = 0; i < rewardsListLength; i++) {
            uint256 amount = claimedAmounts[i];
            address reward = rewardsList[i];
            if (amount == 0 || reward == address(0)) {
                continue;
            }
            _transferRewards(to, reward, amount);
            emit RewardsClaimed(user, reward, to, claimer, amount);
        }
        return (rewardsList, claimedAmounts);
    }

    /// @notice Transfer rewards directly from this contract to user
    function _transferRewards(
        address to,
        address reward,
        uint256 amount
    ) internal {
        IERC20(reward).safeTransfer(to, amount);
    }

    function _getUserAssetBalances(
        address[] calldata assets,
        address user
    )
        internal
        view
        override
        returns (RewardsDataTypes.UserAssetBalance[] memory)
    {
        RewardsDataTypes.UserAssetBalance[]
            memory userAssetBalances = new RewardsDataTypes.UserAssetBalance[](
                assets.length
            );
        for (uint256 i = 0; i < assets.length; i++) {
            userAssetBalances[i].asset = assets[i];
            userAssetBalances[i].userBalance = IScaledBalanceToken(assets[i])
                .scaledBalanceOf(user);
            userAssetBalances[i].totalSupply = IScaledBalanceToken(assets[i])
                .scaledTotalSupply();
        }
        return userAssetBalances;
    }

    // ============ AAVE Interface Stubs (unused but required) ============

    function getClaimer(address) external pure override returns (address) {
        return address(0);
    }

    function getRewardOracle(address) external pure override returns (address) {
        return address(0);
    }

    function getTransferStrategy(
        address
    ) external pure override returns (address) {
        return address(0);
    }

    function setClaimer(address, address) external override {}

    function setTransferStrategy(
        address,
        ITransferStrategyBase
    ) external override {}

    function setRewardOracle(address, AggregatorInterface) external override {}

    function configureAssets(
        RewardsDataTypes.RewardsConfigInput[] memory config
    ) external override onlyEmissionManager {
        for (uint256 i = 0; i < config.length; i++) {
            config[i].totalSupply = IScaledBalanceToken(config[i].asset)
                .scaledTotalSupply();
        }
        _configureAssets(config);
    }

    function handleAction(
        address user,
        uint256 totalSupply,
        uint256 userBalance
    ) external override {
        if (address(activityTracker) != address(0)) {
            activityTracker.handleAction(
                msg.sender,
                user,
                totalSupply,
                userBalance
            );
        }
    }

    function claimRewardsOnBehalf(
        address[] calldata,
        uint256,
        address,
        address,
        address
    ) external pure override returns (uint256) {
        revert("Not supported");
    }

    function claimAllRewardsOnBehalf(
        address[] calldata,
        address,
        address
    ) external pure override returns (address[] memory, uint256[] memory) {
        revert("Not supported");
    }

    // ============ Emergency Pause ============

    /// @notice Pause reward claims
    function pause() external canPause {
        _pause();
    }

    /// @notice Unpause operations
    function unpause() external canPause {
        _unpause();
    }
}
