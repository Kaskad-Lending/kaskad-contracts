// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IScaledBalanceToken} from "@aave-v3-origin/src/contracts/interfaces/IScaledBalanceToken.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";
import {IKaskadActivityTracker} from "../interfaces/IKaskadActivityTracker.sol";
import {KaskadRewardsController} from "../KaskadRewardsController.sol";

contract KaskadActivityTracker is EpochConfig, Ownable2Step, IKaskadActivityTracker {
    using SafeERC20 for IERC20;

    IKaskadStrategy public immutable STRATEGY;
    KaskadRewardsController public REWARDS;

    mapping(address => mapping(address => mapping(uint256 => uint256))) public epochIndexSnapshot;

    mapping(address => mapping(address => uint256)) public lastSnapshotEpoch;

    mapping(address => mapping(address => uint256)) public rewardActivationEpoch;
    mapping(address => mapping(address => uint256)) public rewardActivationIndex;
    mapping(address => mapping(address => bool)) public rewardActivationRegistered;

    mapping(address => mapping(address => mapping(uint256 => uint256))) internal _epochStartIndexCache;

    mapping(address => mapping(address => mapping(address => UserRewards))) public _userRewards;

    struct ProcessContext {
        address user;
        address asset;
        uint64 eligibleSince;
        uint256 assetUnit;
        uint256 currentEpoch;
        uint256 eligibleEpoch;
        uint16 threshold;
        uint16 supplierThreshold;
        uint16 borrowerThreshold;
        uint64 supplierSince;
        uint64 borrowerSince;
    }

    mapping(address => mapping(address => uint256)) public userBalTimeCumulative;

    mapping(address => mapping(address => uint256)) public userTwabLastUpdate;

    mapping(address => mapping(address => mapping(uint256 => uint256))) public userEpochStartCumulative;

    mapping(address => mapping(address => uint256)) public userTwabLastEpoch;

    mapping(address => mapping(address => uint256)) public userTwabFirstEpochPlusOne;

    mapping(address => uint256) public totalSupplyTimeCumulative;

    mapping(address => uint256) public totalSupplyTwabLastUpdate;

    mapping(address => mapping(uint256 => uint256)) public totalSupplyEpochStartCumulative;

    mapping(address => uint256) public totalSupplyTwabLastEpoch;

    mapping(address => uint256) public totalSupplyTwabFirstEpochPlusOne;

    struct TvlCheckpoint {
        uint64 timestamp;
        uint192 cumulative;
    }

    uint256 public tvlCumulative;

    uint256 public lastTvlValue;

    uint256 public lastTvlUpdateTime;

    TvlCheckpoint[8] public tvlCheckpoints;

    uint8 public tvlCheckpointIndex;

    uint256 public constant TVL_CHECKPOINT_INTERVAL = 1 days;

    uint256 public constant TWAP_PERIOD = 7 days;

    uint256 public constant MIN_STALENESS = 1 hours;

    error OnlyRewardsController();

    event RewardsControllerSet(address indexed rewardsController);

    modifier onlyRewardsController() {
        if (msg.sender != address(REWARDS)) revert OnlyRewardsController();
        _;
    }

    constructor(
        IKaskadStrategy strategy_,
        KaskadRewardsController rewards_,
        uint256 epochStartTimestamp,
        uint256 epochDuration,
        address admin_
    ) Ownable(admin_) EpochConfig(epochStartTimestamp, epochDuration) {
        if (address(strategy_) == address(0) || address(rewards_) == address(0)) {
            revert ZeroAddress();
        }
        STRATEGY = strategy_;
        REWARDS = rewards_;
        emit RewardsControllerSet(address(rewards_));
    }

    function setRewardsController(address rewards_) external onlyOwner {
        if (rewards_ == address(0)) revert ZeroAddress();
        REWARDS = KaskadRewardsController(rewards_);
        emit RewardsControllerSet(rewards_);
    }

    function registerRewardActivation(address asset, address reward, uint256 activationEpoch, uint256 activationIndex)
        external
        onlyRewardsController
    {
        if (asset == address(0) || reward == address(0)) revert ZeroAddress();
        if (rewardActivationRegistered[asset][reward]) return;

        rewardActivationRegistered[asset][reward] = true;
        rewardActivationEpoch[asset][reward] = activationEpoch;
        rewardActivationIndex[asset][reward] = activationIndex;
        lastSnapshotEpoch[asset][reward] = activationEpoch;
        _epochStartIndexCache[asset][reward][activationEpoch] = activationIndex + 1;

        emit RewardActivationRegistered(asset, reward, activationEpoch, activationIndex);
    }

    function handleAction(address asset, address user, uint256 totalSupply, uint256 userBalance)
        external
        onlyRewardsController
    {
        uint256 currentEpoch = current();
        _updateTvlAccumulator();
        _maybeSnapshotPreviousEpoch(asset, currentEpoch);

        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);
        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(asset, r);
            _initializeUserReward(_userRewards[user][asset][reward], asset, reward, currentEpoch);
        }

        _updateUserTwab(user, asset, currentEpoch, userBalance);
        _updateTotalSupplyTwab(asset, currentEpoch, totalSupply);
        _closeForAsset(user, asset, currentEpoch);
        _syncAndFinalizeEligibility(user, currentEpoch);
    }

    function _syncAndFinalizeEligibility(address user, uint256 currentEpoch) internal {
        (,,, uint64 oldSupplierSince, uint64 oldBorrowerSince,,,) = STRATEGY.userEpochState(user);
        STRATEGY.syncParticipation(user);
        (,,,,,, bool supplierEligible, bool borrowerEligible) = STRATEGY.userEpochState(user);
        if (oldSupplierSince != 0 && !supplierEligible) {
            _finalizeAllAssetsForUser(user, oldSupplierSince, true, currentEpoch);
            STRATEGY.resetSupplierEligibility(user);
        }
        if (oldBorrowerSince != 0 && !borrowerEligible) {
            _finalizeAllAssetsForUser(user, oldBorrowerSince, false, currentEpoch);
            STRATEGY.resetBorrowerEligibility(user);
        }
    }

    function _finalizeAllAssetsForUser(address user, uint64 eligibleSince, bool isSupplier, uint256 currentEpoch)
        internal
    {
        address[] memory assets = REWARDS.getAssetsList();
        ProcessContext memory ctx;
        ctx.user = user;
        ctx.eligibleSince = eligibleSince;
        ctx.currentEpoch = currentEpoch;
        ctx.eligibleEpoch = eligibleSince < START_TIMESTAMP ? 0 : (eligibleSince - START_TIMESTAMP) / DURATION;
        ctx.threshold = isSupplier ? STRATEGY.supplierUptimeThresholdBps() : STRATEGY.borrowerUptimeThresholdBps();

        for (uint256 i = 0; i < assets.length; ++i) {
            ctx.asset = assets[i];
            _maybeSnapshotPreviousEpoch(ctx.asset, currentEpoch);
            uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(ctx.asset);
            if (numRewards == 0) continue;
            ctx.assetUnit = 10 ** REWARDS.getAssetDecimals(ctx.asset);

            for (uint128 r = 0; r < numRewards; ++r) {
                address reward = REWARDS.getAssetReward(ctx.asset, r);
                UserRewards storage ur = _userRewards[user][ctx.asset][reward];
                if (!_initializeUserReward(ur, ctx.asset, reward, currentEpoch)) continue;
                if (ur.lastClaimedEpoch >= ctx.currentEpoch) continue;
                _settleReward(ctx, reward, ur);
            }
        }

        emit EligibilityFinalized(user, address(0), eligibleSince, isSupplier);
    }

    function closeUserEpochs(address[] calldata assets, address user) external {
        uint256 currentEpoch = current();
        for (uint256 i = 0; i < assets.length; ++i) {
            address asset = assets[i];
            _updateUserTwab(user, asset, currentEpoch, IScaledBalanceToken(asset).scaledBalanceOf(user));
            _updateTotalSupplyTwab(asset, currentEpoch, IScaledBalanceToken(asset).scaledTotalSupply());
            _closeForAsset(user, asset, currentEpoch);
        }
        _syncAndFinalizeEligibility(user, currentEpoch);
    }

    function snapshotPreviousEpochs() external onlyRewardsController {
        uint256 currentEpoch = current();
        if (currentEpoch == 0) return;

        address[] memory assets = REWARDS.getAssetsList();
        for (uint256 i = 0; i < assets.length; ++i) {
            address asset = assets[i];
            _updateTotalSupplyTwab(asset, currentEpoch, IScaledBalanceToken(asset).scaledTotalSupply());
            _maybeSnapshotPreviousEpoch(asset, currentEpoch);
        }
    }

    function _closeForAsset(address user, address asset, uint256 currentEpoch) internal {
        _maybeSnapshotPreviousEpoch(asset, currentEpoch);
        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);
        if (numRewards == 0) return;

        ProcessContext memory ctx;
        ctx.user = user;
        ctx.asset = asset;
        ctx.currentEpoch = currentEpoch;
        ctx.assetUnit = 10 ** REWARDS.getAssetDecimals(asset);
        (,,, ctx.supplierSince, ctx.borrowerSince,,,) = STRATEGY.userEpochState(user);
        ctx.supplierThreshold = STRATEGY.supplierUptimeThresholdBps();
        ctx.borrowerThreshold = STRATEGY.borrowerUptimeThresholdBps();

        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(ctx.asset, r);
            UserRewards storage ur = _userRewards[ctx.user][ctx.asset][reward];
            if (!_initializeUserReward(ur, ctx.asset, reward, currentEpoch)) continue;
            if (ur.lastClaimedEpoch >= ctx.currentEpoch) continue;
            _settleReward(ctx, reward, ur);
        }
    }

    function _initializeUserReward(UserRewards storage ur, address asset, address reward, uint256 currentEpoch)
        internal
        returns (bool)
    {
        if (ur.initialized) return true;
        if (!rewardActivationRegistered[asset][reward]) return false;

        uint256 activationEpoch = rewardActivationEpoch[asset][reward];
        if (currentEpoch < activationEpoch) return false;

        ur.userIndex = uint128(rewardActivationIndex[asset][reward]);
        ur.lastClaimedEpoch = uint64(activationEpoch);
        ur.initialized = true;
        return true;
    }

    function _settleReward(ProcessContext memory ctx, address reward, UserRewards storage ur) internal {
        uint256 processedEpoch = ur.lastClaimedEpoch;
        uint256 startIndex = ur.userIndex;
        if (ctx.eligibleSince != 0 && processedEpoch < ctx.eligibleEpoch) {
            processedEpoch = ctx.eligibleEpoch;
            startIndex = _getEpochStartIndexForInitialization(ctx.asset, reward, processedEpoch);
        }

        while (processedEpoch < ctx.currentEpoch) {
            uint256 snapshotEpoch = _findNextSnapshot(ctx.asset, reward, processedEpoch, ctx.currentEpoch);
            if (snapshotEpoch == type(uint256).max) break;

            uint256 endIndex = epochIndexSnapshot[ctx.asset][reward][snapshotEpoch];
            if (endIndex > startIndex) {
                uint256 epochRewards =
                    (_getUserTwabForEpoch(ctx.user, ctx.asset, snapshotEpoch) * (endIndex - startIndex)) / ctx.assetUnit;
                bool eligible = ctx.eligibleSince == 0
                    ? _isUserEligibleForEpoch(ctx, snapshotEpoch)
                    : _checkEpochEligibility(ctx.eligibleSince, snapshotEpoch, ctx.threshold);
                _distributeEpochRewards(ctx.user, ctx.asset, reward, snapshotEpoch, epochRewards, eligible);
                startIndex = endIndex;
            }

            processedEpoch = snapshotEpoch + 1;
        }

        ur.userIndex = uint128(REWARDS.getRewardIndex(ctx.asset, reward));
        ur.lastClaimedEpoch = uint64(ctx.currentEpoch);
    }

    function _findNextSnapshot(address asset, address reward, uint256 fromEpoch, uint256 toEpoch)
        internal
        view
        returns (uint256)
    {
        for (uint256 e = fromEpoch; e < toEpoch; e++) {
            if (epochIndexSnapshot[asset][reward][e] != 0) {
                return e;
            }
        }
        return type(uint256).max;
    }

    function _maybeSnapshotPreviousEpoch(address asset, uint256 currentEpoch) internal {
        if (currentEpoch == 0) return;

        uint256 numRewards = REWARDS.getAssetAvailableRewardsCount(asset);
        for (uint128 r = 0; r < numRewards; ++r) {
            address reward = REWARDS.getAssetReward(asset, r);
            if (!rewardActivationRegistered[asset][reward]) continue;
            uint256 activationEpoch = rewardActivationEpoch[asset][reward];
            if (currentEpoch <= activationEpoch) continue;
            if (lastSnapshotEpoch[asset][reward] < activationEpoch) {
                lastSnapshotEpoch[asset][reward] = activationEpoch;
            }
            if (lastSnapshotEpoch[asset][reward] < currentEpoch) _snapshotEpoch(asset, reward, currentEpoch);
        }
    }

    function _snapshotEpoch(address asset, address reward, uint256 currentEpoch) internal {
        uint256 activationEpoch = rewardActivationEpoch[asset][reward];
        uint256 fromEpoch =
            lastSnapshotEpoch[asset][reward] < activationEpoch ? activationEpoch : lastSnapshotEpoch[asset][reward];

        for (uint256 e = fromEpoch; e < currentEpoch; ++e) {
            uint256 actualTotalSupply = _getTotalSupplyTwabForEpoch(asset, e);
            if (actualTotalSupply == 0) actualTotalSupply = IScaledBalanceToken(asset).scaledTotalSupply();
            uint256 index = REWARDS.updateRewardIndexForTracker(asset, reward, actualTotalSupply, EpochConfig.end(e));
            epochIndexSnapshot[asset][reward][e] = index;
            emit EpochIndexSnapshot(asset, reward, e, index);
            _epochStartIndexCache[asset][reward][e + 1] = index + 1;
        }
        lastSnapshotEpoch[asset][reward] = currentEpoch;
    }

    function _getEpochStartIndexForInitialization(address asset, address reward, uint256 epochId)
        internal
        returns (uint256)
    {
        uint256 cached = _epochStartIndexCache[asset][reward][epochId];
        if (cached != 0) {
            return cached - 1;
        }

        if (epochId > 0) {
            uint256 previousEpochIndex = epochIndexSnapshot[asset][reward][epochId - 1];
            if (previousEpochIndex != 0) {
                _epochStartIndexCache[asset][reward][epochId] = previousEpochIndex + 1;
                return previousEpochIndex;
            }
        }

        uint256 index = REWARDS.getRewardIndex(asset, reward);
        _epochStartIndexCache[asset][reward][epochId] = index + 1;
        return index;
    }

    function _isUserEligibleForEpoch(ProcessContext memory ctx, uint256 epochId) internal view returns (bool) {
        return (ctx.supplierSince != 0 && _checkEpochEligibility(ctx.supplierSince, epochId, ctx.supplierThreshold))
            || (ctx.borrowerSince != 0 && _checkEpochEligibility(ctx.borrowerSince, epochId, ctx.borrowerThreshold));
    }

    function _distributeEpochRewards(
        address user,
        address asset,
        address reward,
        uint256 epochId,
        uint256 epochRewards,
        bool eligible
    ) internal {
        if (epochRewards == 0) return;

        if (eligible) {
            REWARDS.recordAccruedReward(user, asset, reward, epochRewards);
        } else {
            REWARDS.recordUndistributed(reward, epochRewards);
        }
        emit EpochClosed(user, asset, reward, epochId, epochRewards, eligible);
    }

    function _checkEpochEligibility(uint64 eligibleSince, uint256 epochId, uint16 thresholdBps)
        internal
        view
        returns (bool)
    {
        if (eligibleSince == 0) return false;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        if (eligibleSince >= epochEnd) return false;
        uint256 effectiveStart = eligibleSince > epochStart ? eligibleSince : epochStart;
        uint256 effectiveEnd = block.timestamp < epochEnd ? block.timestamp : epochEnd;
        if (effectiveStart >= effectiveEnd) return false;
        return ((effectiveEnd - effectiveStart) * 10000) / EpochConfig.DURATION >= thresholdBps;
    }

    function _updateUserTwab(address user, address asset, uint256 currentEpoch, uint256 currentBalance) internal {
        uint256 lastUpdate = userTwabLastUpdate[user][asset];

        if (lastUpdate == 0) {
            userTwabLastUpdate[user][asset] = block.timestamp;
            userEpochStartCumulative[user][asset][currentEpoch] = 0;
            userTwabLastEpoch[user][asset] = currentEpoch;
            userTwabFirstEpochPlusOne[user][asset] = currentEpoch + 1;
            return;
        }

        uint256 cumBefore = userBalTimeCumulative[user][asset];
        uint256 elapsed = block.timestamp - lastUpdate;

        uint256 lastEpoch = userTwabLastEpoch[user][asset];
        if (currentEpoch > lastEpoch) {
            for (uint256 e = lastEpoch + 1; e <= currentEpoch; e++) {
                uint256 epochStart = EpochConfig.start(e);
                userEpochStartCumulative[user][asset][e] = cumBefore + currentBalance * (epochStart - lastUpdate);
            }
            userTwabLastEpoch[user][asset] = currentEpoch;
        }

        userBalTimeCumulative[user][asset] = cumBefore + currentBalance * elapsed;
        userTwabLastUpdate[user][asset] = block.timestamp;
    }

    function _getUserTwabForEpoch(address user, address asset, uint256 epochId) internal view returns (uint256) {
        uint256 lastUpdate = userTwabLastUpdate[user][asset];
        if (lastUpdate == 0) return 0;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        uint256 cumStored = userBalTimeCumulative[user][asset];
        uint256 lastEpoch = userTwabLastEpoch[user][asset];
        uint256 currentBalance = IScaledBalanceToken(asset).scaledBalanceOf(user);
        uint256 firstEpochPlusOne = userTwabFirstEpochPlusOne[user][asset];

        if (firstEpochPlusOne != 0 && epochId + 1 < firstEpochPlusOne) return 0;

        uint256 cumAtStart;
        if (epochId <= lastEpoch) {
            cumAtStart = userEpochStartCumulative[user][asset][epochId];
        } else if (lastUpdate <= epochStart) {
            cumAtStart = cumStored + currentBalance * (epochStart - lastUpdate);
        } else {
            cumAtStart = 0;
        }

        uint256 cumAtEnd;
        if (epochId + 1 <= lastEpoch) {
            cumAtEnd = userEpochStartCumulative[user][asset][epochId + 1];
        } else if (lastUpdate >= epochEnd) {
            uint256 backfill = currentBalance * (lastUpdate - epochEnd);
            if (cumStored <= backfill) return 0;
            cumAtEnd = cumStored - backfill;
        } else {
            cumAtEnd = cumStored + currentBalance * (epochEnd - lastUpdate);
        }

        if (cumAtEnd <= cumAtStart) return 0;
        return (cumAtEnd - cumAtStart) / DURATION;
    }

    function _updateTotalSupplyTwab(address asset, uint256 currentEpoch, uint256 currentTotalSupply) internal {
        uint256 lastUpdate = totalSupplyTwabLastUpdate[asset];

        if (lastUpdate == 0) {
            totalSupplyTwabLastUpdate[asset] = block.timestamp;
            totalSupplyEpochStartCumulative[asset][currentEpoch] = 0;
            totalSupplyTwabLastEpoch[asset] = currentEpoch;
            totalSupplyTwabFirstEpochPlusOne[asset] = currentEpoch + 1;
            return;
        }

        uint256 cumBefore = totalSupplyTimeCumulative[asset];
        uint256 elapsed = block.timestamp - lastUpdate;

        uint256 lastEpoch = totalSupplyTwabLastEpoch[asset];
        if (currentEpoch > lastEpoch) {
            for (uint256 e = lastEpoch + 1; e <= currentEpoch; e++) {
                uint256 epochStart = EpochConfig.start(e);
                totalSupplyEpochStartCumulative[asset][e] = cumBefore + currentTotalSupply * (epochStart - lastUpdate);
            }
            totalSupplyTwabLastEpoch[asset] = currentEpoch;
        }

        totalSupplyTimeCumulative[asset] = cumBefore + currentTotalSupply * elapsed;
        totalSupplyTwabLastUpdate[asset] = block.timestamp;
    }

    function _getTotalSupplyTwabForEpoch(address asset, uint256 epochId) internal view returns (uint256) {
        uint256 lastUpdate = totalSupplyTwabLastUpdate[asset];
        if (lastUpdate == 0) return 0;

        uint256 epochStart = EpochConfig.start(epochId);
        uint256 epochEnd = EpochConfig.end(epochId);
        uint256 cumStored = totalSupplyTimeCumulative[asset];
        uint256 lastEpoch = totalSupplyTwabLastEpoch[asset];
        uint256 currentTotalSupply = IScaledBalanceToken(asset).scaledTotalSupply();
        uint256 firstEpochPlusOne = totalSupplyTwabFirstEpochPlusOne[asset];

        if (firstEpochPlusOne != 0 && epochId + 1 < firstEpochPlusOne) return 0;

        uint256 cumAtStart;
        if (epochId <= lastEpoch) {
            cumAtStart = totalSupplyEpochStartCumulative[asset][epochId];
        } else if (lastUpdate <= epochStart) {
            cumAtStart = cumStored + currentTotalSupply * (epochStart - lastUpdate);
        } else {
            cumAtStart = 0;
        }

        uint256 cumAtEnd;
        if (epochId + 1 <= lastEpoch) {
            cumAtEnd = totalSupplyEpochStartCumulative[asset][epochId + 1];
        } else if (lastUpdate >= epochEnd) {
            uint256 backfill = currentTotalSupply * (lastUpdate - epochEnd);
            if (cumStored <= backfill) return 0;
            cumAtEnd = cumStored - backfill;
        } else {
            cumAtEnd = cumStored + currentTotalSupply * (epochEnd - lastUpdate);
        }

        if (cumAtEnd <= cumAtStart) return 0;
        return (cumAtEnd - cumAtStart) / DURATION;
    }

    function getUserTwabForEpoch(address user, address asset, uint256 epochId) external view returns (uint256) {
        return _getUserTwabForEpoch(user, asset, epochId);
    }

    function getTotalSupplyTwabForEpoch(address asset, uint256 epochId) external view returns (uint256) {
        return _getTotalSupplyTwabForEpoch(asset, epochId);
    }

    function _updateTvlAccumulator() internal {
        uint256 elapsed = block.timestamp - lastTvlUpdateTime;
        if (elapsed == 0) return;

        if (lastTvlUpdateTime > 0) {
            tvlCumulative += lastTvlValue * elapsed;
        }

        lastTvlValue = STRATEGY.getProtocolTVL();
        lastTvlUpdateTime = block.timestamp;

        TvlCheckpoint storage lastCp = tvlCheckpoints[tvlCheckpointIndex];
        if (block.timestamp >= uint256(lastCp.timestamp) + TVL_CHECKPOINT_INTERVAL || lastCp.timestamp == 0) {
            tvlCheckpointIndex = (tvlCheckpointIndex + 1) % 8;
            tvlCheckpoints[tvlCheckpointIndex] =
                TvlCheckpoint({timestamp: uint64(block.timestamp), cumulative: uint192(tvlCumulative)});
        }
    }

    function _findCheckpointBefore(uint256 targetTime) internal view returns (uint256 timestamp, uint256 cumulative) {
        uint256 bestTime = 0;
        uint256 bestCumulative = 0;

        for (uint8 i = 0; i < 8; i++) {
            TvlCheckpoint storage cp = tvlCheckpoints[i];
            uint256 cpTime = uint256(cp.timestamp);

            if (cpTime > 0 && cpTime <= targetTime && cpTime > bestTime) {
                bestTime = cpTime;
                bestCumulative = uint256(cp.cumulative);
            }
        }

        return (bestTime, bestCumulative);
    }

    function getTwapTVL() external view returns (uint256) {
        uint256 targetTime = block.timestamp - TWAP_PERIOD;
        (uint256 pastTime, uint256 pastCumulative) = _findCheckpointBefore(targetTime);

        if (pastTime == 0) return 0;

        uint256 safeTime = block.timestamp > MIN_STALENESS ? block.timestamp - MIN_STALENESS : 0;

        if (lastTvlUpdateTime > safeTime) {
            safeTime = lastTvlUpdateTime;
        }

        if (safeTime <= pastTime) return 0;

        uint256 elapsed = safeTime - lastTvlUpdateTime;
        uint256 currentCumulative = tvlCumulative;
        if (elapsed > 0 && lastTvlUpdateTime > 0) {
            currentCumulative += lastTvlValue * elapsed;
        }

        uint256 timeDelta = safeTime - pastTime;
        return (currentCumulative - pastCumulative) / timeDelta;
    }

    function hasTwapHistory() external view returns (bool) {
        uint256 targetTime = block.timestamp - TWAP_PERIOD;
        (uint256 pastTime,) = _findCheckpointBefore(targetTime);
        return pastTime > 0;
    }
}
