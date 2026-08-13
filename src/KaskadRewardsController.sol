// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {RewardsDistributor} from "@aave-v3-origin/src/contracts/rewards/RewardsDistributor.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {IScaledBalanceToken} from "@aave-v3-origin/src/contracts/interfaces/IScaledBalanceToken.sol";
import {IKaskadActivityTracker} from "./interfaces/IKaskadActivityTracker.sol";
import {IKaskadStrategy} from "./interfaces/IKaskadStrategy.sol";
import {IEmissionManager} from "./interfaces/IEmissionManager.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {EpochConfig} from "./config/kaskad/EpochConfig.sol";
import {Errors} from "./utils/Errors.sol";

interface IBurnable {
    function burn(uint256 amount) external;
}

interface IKaskadRewardsIndexSource {
    function getAssetsList() external view returns (address[] memory);
    function getAssetIndex(address asset, address reward) external view returns (uint256, uint256);
}

contract KaskadRewardsController is
    Initializable,
    RewardsDistributor,
    ReentrancyGuard,
    Pausable,
    Ownable2Step,
    Errors,
    EpochConfig
{
    using SafeERC20 for IERC20;

    uint256 public constant MAX_SYNC_BATCH_SIZE = 24;

    address public constant PREVIOUS_CONTROLLER = 0xf8dbB86662B63c4a8cF5a88d9517c22bD78C73dB;

    IAaveOracle public immutable ORACLE;
    IBurnable public immutable KSKD_TOKEN;

    IKaskadStrategy public strategy;

    address public pauser;

    IKaskadActivityTracker public activityTracker;

    mapping(uint256 => mapping(address => uint256)) public undistributedPerEpoch;

    mapping(uint256 => mapping(address => uint256)) public recycledForEpoch;

    mapping(address => mapping(address => uint256)) public rewardActivationEpoch;
    mapping(address => mapping(address => uint256)) public rewardActivationIndex;
    mapping(address => mapping(address => bool)) public rewardActivationRegistered;

    error SeedAfterWiring();
    error SeedBeforeConfigure(address asset);
    error SeedIndexNotZero(address asset);

    event RewardIndexSeeded(address indexed asset, address indexed reward, uint256 index);
    event UndistributedAccumulated(uint256 indexed epoch, address indexed reward, uint256 amount);
    event UndistributedRecycled(
        uint256 indexed epoch, uint256 indexed targetEpoch, address indexed reward, uint256 toNextEpoch, uint256 toBurn
    );
    event RewardActivationRegistered(
        address indexed asset, address indexed reward, uint256 indexed activationEpoch, uint256 activationIndex
    );

    uint256 public nextEpochToProcess;

    event ActivityTrackerSet(address indexed tracker);
    event ActivityTrackerHookFailed(address indexed tracker, bytes reason);
    event EpochSyncHookFailed(bytes reason);
    event PauserSet(address indexed oldPauser, address indexed newPauser);
    event StrategySet(address indexed oldStrategy, address indexed newStrategy);
    event RewardsClaimed(
        address indexed user, address indexed reward, address indexed to, address claimer, uint256 amount
    );

    error OracleZeroAddress();
    error ActivityTrackerUnauthorized();
    error ActivityTrackerZeroAddress();
    error ActivityTrackerInvalidAddress();
    error EmissionAdminUnauthorized();
    error IndexOverflow();
    error EpochSnapshotOutOfOrder(
        address asset, address reward, uint256 lastUpdateTimestamp, uint256 epochEndTimestamp
    );

    struct RewardIndexUpdateContext {
        uint256 assetUnit;
        uint256 oldLastUpdate;
        uint256 toTimestamp;
        uint256 oldIndex;
        uint256 emissionPerSecond;
        uint256 distributionEnd;
        uint256 fromTimestamp;
    }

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
        if (msg.sender != pauser) {
            revert EmissionAdminUnauthorized();
        }
        _;
    }

    constructor(
        address emissionManager,
        address oracle,
        address strategy_,
        address kskdToken,
        uint256 epochStartTimestamp,
        uint256 epochDuration,
        address admin,
        address pauser_
    ) RewardsDistributor(emissionManager) Ownable(admin) EpochConfig(epochStartTimestamp, epochDuration) {
        if (oracle == address(0)) revert OracleZeroAddress();
        if (strategy_ == address(0)) revert OracleZeroAddress();
        if (kskdToken == address(0)) revert OracleZeroAddress();
        if (pauser_ == address(0)) revert OracleZeroAddress();
        ORACLE = IAaveOracle(oracle);
        strategy = IKaskadStrategy(strategy_);
        KSKD_TOKEN = IBurnable(kskdToken);
        pauser = pauser_;
        emit PauserSet(address(0), pauser_);
        emit StrategySet(address(0), strategy_);
    }

    function setPauser(address newPauser) external onlyOwner {
        if (newPauser == address(0)) revert OracleZeroAddress();
        emit PauserSet(pauser, newPauser);
        pauser = newPauser;
    }

    function setStrategy(address newStrategy) external onlyOwner {
        if (newStrategy == address(0)) revert OracleZeroAddress();
        emit StrategySet(address(strategy), newStrategy);
        strategy = IKaskadStrategy(newStrategy);
    }

    function initialize(address tracker) external initializer onlyOwner {
        if (tracker == address(0)) {
            revert ActivityTrackerZeroAddress();
        }
        _validateTracker(tracker);
        activityTracker = IKaskadActivityTracker(tracker);
        _registerExistingRewardActivationsForTracker();
        emit ActivityTrackerSet(tracker);
    }

    function setActivityTracker(address tracker) external onlyOwner {
        if (tracker == address(0)) {
            revert ActivityTrackerZeroAddress();
        }
        _validateTracker(tracker);
        activityTracker = IKaskadActivityTracker(tracker);
        _registerExistingRewardActivationsForTracker();
        emit ActivityTrackerSet(tracker);
    }

    function seedRewardIndex() external onlyOwner {
        if (address(activityTracker) != address(0)) revert SeedAfterWiring();
        address reward = address(KSKD_TOKEN);
        address[] memory assets = IKaskadRewardsIndexSource(PREVIOUS_CONTROLLER).getAssetsList();
        for (uint256 i = 0; i < assets.length; ++i) {
            address asset = assets[i];
            RewardsDataTypes.RewardData storage rd = _assets[asset].rewards[reward];

            if (rd.lastUpdateTimestamp == 0) revert SeedBeforeConfigure(asset);
            if (rd.index != 0) revert SeedIndexNotZero(asset);
            (, uint256 newIndex) = IKaskadRewardsIndexSource(PREVIOUS_CONTROLLER).getAssetIndex(asset, reward);
            rd.index = SafeCast.toUint104(newIndex);
            rd.lastUpdateTimestamp = uint32(block.timestamp);
            emit RewardIndexSeeded(asset, reward, newIndex);
        }
    }

    function _syncEpochs(uint256 maxEpochs) internal returns (uint256 processed) {
        uint256 currentEpoch = current();
        uint256 limit = maxEpochs > MAX_SYNC_BATCH_SIZE ? MAX_SYNC_BATCH_SIZE : maxEpochs;
        while (processed < limit && nextEpochToProcess < currentEpoch) {
            bool ok = _processFinishedEpoch(nextEpochToProcess, currentEpoch);
            if (!ok) {
                return processed;
            }
            unchecked {
                ++nextEpochToProcess;
                ++processed;
            }
        }

        if (currentEpoch != 0 && recycledForEpoch[currentEpoch][address(KSKD_TOKEN)] != 0) {
            _snapshotPreviousEpochs();
        }
        _updateEmissionRate(currentEpoch);
    }

    function _snapshotPreviousEpochs() internal {
        if (address(activityTracker) != address(0)) {
            activityTracker.snapshotPreviousEpochs();
        }
    }

    function syncEpochs(uint256 maxEpochs) external nonReentrant returns (uint256 processed) {
        return _syncEpochs(maxEpochs == 0 ? MAX_SYNC_BATCH_SIZE : maxEpochs);
    }

    function _processFinishedEpoch(uint256 epoch, uint256 currentEpoch) internal returns (bool ok) {
        try IEmissionManager(EMISSION_MANAGER).maybeDistributeEpoch(epoch) {}
        catch {
            return false;
        }
        _autoRecycleEpoch(epoch, currentEpoch);
        return true;
    }

    function _autoRecycleEpoch(uint256 epoch, uint256 currentEpoch) internal {
        address reward = address(KSKD_TOKEN);

        uint256 undistributed = undistributedPerEpoch[epoch][reward];
        if (undistributed == 0) return;

        uint16 toNextEpochBps = strategy.undistributedToNextEpochBps();
        uint256 toNextEpoch = (undistributed * toNextEpochBps) / 10000;
        uint256 toBurn = undistributed - toNextEpoch;
        uint256 targetEpoch = epoch + 1;
        if (targetEpoch < currentEpoch) {
            targetEpoch = currentEpoch;
        }

        if (toNextEpoch > 0) {
            recycledForEpoch[targetEpoch][reward] += toNextEpoch;
        }

        if (toBurn > 0) {
            KSKD_TOKEN.burn(toBurn);
        }

        delete undistributedPerEpoch[epoch][reward];

        emit UndistributedRecycled(epoch, targetEpoch, reward, toNextEpoch, toBurn);
    }

    function _updateEmissionRate(uint256 currentEpoch) internal {
        if (currentEpoch == 0) return;

        address reward = address(KSKD_TOKEN);
        uint256 rollover = recycledForEpoch[currentEpoch][reward];

        if (rollover == 0) return;

        IEmissionManager(EMISSION_MANAGER).updateEmissionWithRollover(currentEpoch, rollover);
    }

    function getAssetAvailableRewardsCount(address asset) external view returns (uint256) {
        return _assets[asset].availableRewardsCount;
    }

    function getAssetReward(address asset, uint256 index) external view returns (address) {
        if (index >= _assets[asset].availableRewardsCount) {
            return address(0);
        }
        return _assets[asset].availableRewards[uint128(index)];
    }

    function getRewardIndex(address asset, address reward) external view returns (uint256) {
        return _assets[asset].rewards[reward].index;
    }

    function getCurrentRewardIndex(address asset, address reward) external view returns (uint256) {
        RewardsDataTypes.RewardData storage rewardData = _assets[asset].rewards[reward];
        uint256 totalSupply = IScaledBalanceToken(asset).scaledTotalSupply();
        uint256 assetUnit = 10 ** _assets[asset].decimals;
        (, uint256 freshIndex) = _getAssetIndex(rewardData, totalSupply, assetUnit);
        return freshIndex;
    }

    function getAssetsList() external view returns (address[] memory) {
        return _assetsList;
    }

    function getClaimableRewards(address[] calldata assets, address user)
        external
        view
        returns (address[] memory rewardsList, uint256[] memory claimableAmounts)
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
                claimableAmounts[r] += _assets[asset].rewards[rewardsList[r]].usersData[user].accrued;
            }
        }
        return (rewardsList, claimableAmounts);
    }

    function getClaimableReward(address[] calldata assets, address user, address reward)
        external
        view
        returns (uint256)
    {
        uint256 totalAccrued;
        for (uint256 i = 0; i < assets.length; i++) {
            totalAccrued += _assets[assets[i]].rewards[reward].usersData[user].accrued;
        }
        return totalAccrued;
    }

    function recordAccruedReward(address user, address asset, address reward, uint256 amount)
        external
        onlyActivityTracker
    {
        if (amount == 0) {
            return;
        }

        RewardsDataTypes.RewardData storage rewardData = _assets[asset].rewards[reward];

        uint256 oldAccrued = rewardData.usersData[user].accrued;
        uint256 newAccrued = oldAccrued + amount;

        rewardData.usersData[user].accrued = SafeCast.toUint128(newAccrued);
    }

    function recordUndistributed(address reward, uint256 amount) external onlyActivityTracker {
        if (amount == 0) return;
        uint256 epoch = current();
        undistributedPerEpoch[epoch][reward] += amount;
        emit UndistributedAccumulated(epoch, reward, amount);
    }

    function updateRewardIndexForTracker(address asset, address reward, uint256 totalSupply, uint256 epochEndTimestamp)
        external
        onlyActivityTracker
        returns (uint256)
    {
        RewardsDataTypes.RewardData storage rewardData = _assets[asset].rewards[reward];
        RewardIndexUpdateContext memory ctx;
        ctx.assetUnit = 10 ** _assets[asset].decimals;
        ctx.oldLastUpdate = rewardData.lastUpdateTimestamp;

        if (epochEndTimestamp != 0 && block.timestamp > epochEndTimestamp && ctx.oldLastUpdate > epochEndTimestamp) {
            revert EpochSnapshotOutOfOrder(asset, reward, ctx.oldLastUpdate, epochEndTimestamp);
        }

        ctx.toTimestamp = block.timestamp;
        if (epochEndTimestamp != 0 && ctx.toTimestamp > epochEndTimestamp) {
            ctx.toTimestamp = epochEndTimestamp;
        }

        ctx.oldIndex = rewardData.index;
        ctx.emissionPerSecond = rewardData.emissionPerSecond;
        ctx.distributionEnd = rewardData.distributionEnd;

        if (ctx.toTimestamp > ctx.distributionEnd) {
            ctx.toTimestamp = ctx.distributionEnd;
        }

        ctx.fromTimestamp = ctx.oldLastUpdate;
        if (rewardActivationRegistered[asset][reward]) {
            uint256 activationStart = EpochConfig.start(rewardActivationEpoch[asset][reward]);
            if (ctx.fromTimestamp < activationStart) {
                ctx.fromTimestamp = activationStart;
            }
        }

        if (ctx.toTimestamp > ctx.fromTimestamp && totalSupply > 0 && ctx.emissionPerSecond > 0) {
            uint256 firstTerm = ctx.emissionPerSecond * (ctx.toTimestamp - ctx.fromTimestamp) * ctx.assetUnit;
            assembly {
                firstTerm := div(firstTerm, totalSupply)
            }
            uint256 newIndex = firstTerm + ctx.oldIndex;
            if (newIndex > type(uint104).max) revert IndexOverflow();

            rewardData.index = uint104(newIndex);
            if (ctx.toTimestamp > ctx.oldLastUpdate) {
                rewardData.lastUpdateTimestamp = uint32(ctx.toTimestamp);
            }
            return newIndex;
        }

        if (ctx.toTimestamp > ctx.oldLastUpdate) {
            rewardData.lastUpdateTimestamp = uint32(ctx.toTimestamp);
        }
        return ctx.oldIndex;
    }

    function claimRewards(address[] calldata assets, uint256 amount, address to, address reward)
        external
        whenNotPaused
        returns (uint256)
    {
        if (to == address(0)) revert InvalidToAddress();
        if (address(activityTracker) != address(0)) {
            activityTracker.closeUserEpochs(assets, msg.sender);
        }
        _syncEpochs(MAX_SYNC_BATCH_SIZE);
        return _claimRewards(assets, amount, msg.sender, msg.sender, to, reward);
    }

    function claimRewardsToSelf(address[] calldata assets, uint256 amount, address reward)
        external
        whenNotPaused
        returns (uint256)
    {
        if (address(activityTracker) != address(0)) {
            activityTracker.closeUserEpochs(assets, msg.sender);
        }
        _syncEpochs(MAX_SYNC_BATCH_SIZE);
        return _claimRewards(assets, amount, msg.sender, msg.sender, msg.sender, reward);
    }

    function claimAllRewards(address[] calldata assets, address to)
        external
        whenNotPaused
        returns (address[] memory, uint256[] memory)
    {
        if (to == address(0)) revert InvalidToAddress();
        if (address(activityTracker) != address(0)) {
            activityTracker.closeUserEpochs(assets, msg.sender);
        }
        _syncEpochs(MAX_SYNC_BATCH_SIZE);
        return _claimAllRewards(assets, msg.sender, msg.sender, to);
    }

    function claimAllRewardsToSelf(address[] calldata assets)
        external
        whenNotPaused
        returns (address[] memory, uint256[] memory)
    {
        if (address(activityTracker) != address(0)) {
            activityTracker.closeUserEpochs(assets, msg.sender);
        }
        _syncEpochs(MAX_SYNC_BATCH_SIZE);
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
            RewardsDataTypes.RewardData storage rewardData = _assets[asset].rewards[reward];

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

    function _claimAllRewards(address[] calldata assets, address claimer, address user, address to)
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
                RewardsDataTypes.RewardData storage rewardData = _assets[asset].rewards[reward];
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

    function _transferRewards(address to, address reward, uint256 amount) internal {
        IERC20(reward).safeTransfer(to, amount);
    }

    function _getUserAssetBalances(address[] calldata assets, address user)
        internal
        view
        override
        returns (RewardsDataTypes.UserAssetBalance[] memory)
    {
        RewardsDataTypes.UserAssetBalance[] memory userAssetBalances =
            new RewardsDataTypes.UserAssetBalance[](assets.length);
        for (uint256 i = 0; i < assets.length; i++) {
            userAssetBalances[i].asset = assets[i];
            userAssetBalances[i].userBalance = IScaledBalanceToken(assets[i]).scaledBalanceOf(user);
            userAssetBalances[i].totalSupply = IScaledBalanceToken(assets[i]).scaledTotalSupply();
        }
        return userAssetBalances;
    }

    function configureAssets(RewardsDataTypes.RewardsConfigInput[] memory config) external onlyEmissionAdmin {
        _snapshotPreviousEpochs();
        bool[] memory isNewReward = new bool[](config.length);
        for (uint256 i = 0; i < config.length; i++) {
            isNewReward[i] = _assets[config[i].asset].rewards[config[i].reward].lastUpdateTimestamp == 0;
            config[i].totalSupply = IScaledBalanceToken(config[i].asset).scaledTotalSupply();
        }
        _configureAssets(config);
        for (uint256 i = 0; i < config.length; i++) {
            if (isNewReward[i]) {
                _registerRewardActivation(config[i].asset, config[i].reward);
            }
        }
    }

    function handleAction(address user, uint256 totalSupply, uint256 userBalance) external {
        _safeHandleAction(msg.sender, user, totalSupply, userBalance);
        _safeSyncEpochs();
    }

    function pause() external canPause {
        _pause();
    }

    function unpause() external canPause {
        _unpause();
    }

    function _registerRewardActivation(address asset, address reward) internal {
        if (rewardActivationRegistered[asset][reward]) return;

        uint256 activationEpoch = block.timestamp <= START_TIMESTAMP ? 0 : current() + 1;
        uint256 activationIndex = _assets[asset].rewards[reward].index;

        rewardActivationRegistered[asset][reward] = true;
        rewardActivationEpoch[asset][reward] = activationEpoch;
        rewardActivationIndex[asset][reward] = activationIndex;

        if (address(activityTracker) != address(0)) {
            activityTracker.registerRewardActivation(asset, reward, activationEpoch, activationIndex);
        }

        emit RewardActivationRegistered(asset, reward, activationEpoch, activationIndex);
    }

    function _registerExistingRewardActivationsForTracker() internal {
        for (uint256 i = 0; i < _assetsList.length; ++i) {
            address asset = _assetsList[i];
            uint256 rewardsCount = _assets[asset].availableRewardsCount;
            for (uint128 r = 0; r < rewardsCount; ++r) {
                address reward = _assets[asset].availableRewards[r];
                if (rewardActivationRegistered[asset][reward]) {
                    activityTracker.registerRewardActivation(
                        asset, reward, rewardActivationEpoch[asset][reward], rewardActivationIndex[asset][reward]
                    );
                }
            }
        }
    }

    function _safeHandleAction(address asset, address user, uint256 totalSupply, uint256 userBalance) internal {
        address tracker = address(activityTracker);
        if (tracker == address(0)) return;

        (bool ok, bytes memory reason) =
            tracker.call(abi.encodeCall(IKaskadActivityTracker.handleAction, (asset, user, totalSupply, userBalance)));
        if (!ok) emit ActivityTrackerHookFailed(tracker, reason);
    }

    function _safeSyncEpochs() internal {
        (bool ok, bytes memory reason) = address(this).call(abi.encodeCall(this.syncEpochs, (0)));
        if (!ok) emit EpochSyncHookFailed(reason);
    }

    function _validateTracker(address tracker) internal view {
        if (tracker.code.length == 0) revert ActivityTrackerInvalidAddress();
    }
}
