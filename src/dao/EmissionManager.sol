// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {KSKDEmissionVault} from "./KSKDEmissionVault.sol";
import {IEmissionManager} from "../interfaces/IEmissionManager.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";
import {DecisionParams} from "../utils/DecisionParams.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {IRewardsController} from "@aave-v3-origin/src/contracts/rewards/interfaces/IRewardsController.sol";
import {IRewardsDistributor} from "@aave-v3-origin/src/contracts/rewards/interfaces/IRewardsDistributor.sol";
import {ITransferStrategyBase} from "@aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {AggregatorInterface} from "@aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";

contract EmissionManager is Initializable, Ownable2Step, DecisionParams, IEmissionManager, EpochConfig {
    event EmissionRateUpdated(
        uint256 indexed epoch, uint256 baseEmission, uint256 additionalAmount, uint88 supplierRate
    );
    event RewardsConfiguredSplit(
        address[] supplierAssets, address[] borrowerAssets, uint88 supplierRate, uint88 borrowerRate, uint32 distEnd
    );
    event RewardsControllerSet(address indexed oldRewardsController, address indexed newRewardsController);

    address public rewardsController;
    KSKDEmissionVault public immutable vault;
    address public immutable kskdToken;
    mapping(uint256 => uint256) public appliedRolloverForEpoch;
    IKaskadStrategy public immutable strategy;

    address[] internal _supplierAssets;

    address[] internal _borrowerAssets;

    struct EpochAccrual {
        uint64 lastUpdateTs;
        uint88 supplierRate;
        uint88 borrowerRate;
    }
    mapping(uint256 => EpochAccrual) internal _epochAccrual;

    mapping(uint256 => uint256) public epochAccrued;

    error DuplicateAsset(address asset);
    error UnauthorizedCaller();
    error LegacyConfigureAssetsDisabled();

    modifier onlyRewardsController() {
        if (msg.sender != rewardsController) revert UnauthorizedCaller();
        _;
    }

    constructor(
        address admin,
        KSKDEmissionVault vault_,
        address strategy_,
        address kskdToken_,
        uint256 epochStartTimestamp,
        uint256 epochDuration
    ) Ownable(admin) DecisionParams() EpochConfig(epochStartTimestamp, epochDuration) {
        if (admin == address(0)) revert ZeroAddress();
        if (address(vault_) == address(0)) revert ZeroAddress();
        if (strategy_ == address(0)) revert ZeroAddress();
        if (kskdToken_ == address(0)) revert ZeroAddress();

        vault = vault_;
        strategy = IKaskadStrategy(strategy_);
        kskdToken = kskdToken_;
    }

    function initialize(address rewardsController_) external initializer {
        _setRewardsController(rewardsController_);
    }

    function setRewardsController(address rewardsController_) external onlyOwner {
        _setRewardsController(rewardsController_);
    }

    function configureAssets(address[] calldata) external override {
        revert LegacyConfigureAssetsDisabled();
    }

    function configureAssets(address[] calldata supplierAssets, address[] calldata borrowerAssets) external onlyOwner {
        if (rewardsController == address(0)) revert ZeroAddress();

        _validateAssetSet(supplierAssets, borrowerAssets);

        uint256 epoch = current();

        _captureAccrual(epoch);
        _zeroRemovedAssets(supplierAssets, borrowerAssets);

        _supplierAssets = supplierAssets;
        _borrowerAssets = borrowerAssets;

        uint256 sLen = supplierAssets.length;
        uint256 bLen = borrowerAssets.length;
        uint256 totalLen = sLen + bLen;
        if (totalLen == 0) {
            _recordRates(epoch, 0, 0);
            return;
        }

        uint256 totalEmission = vault.epochEmission(epoch) + appliedRolloverForEpoch[epoch];
        if (totalEmission == 0) {
            _recordRates(epoch, 0, 0);
            _setEmissionRateForGroup(_supplierAssets, 0);
            _setEmissionRateForGroup(_borrowerAssets, 0);
            return;
        }

        (uint88 supplierRate, uint88 borrowerRate) = _budgetedRates(epoch, totalEmission);
        uint32 distEnd = uint32(end(epoch + 12));

        RewardsDataTypes.RewardsConfigInput[] memory configs = new RewardsDataTypes.RewardsConfigInput[](totalLen);

        for (uint256 i = 0; i < sLen; ++i) {
            configs[i] = _buildConfig(supplierAssets[i], supplierRate, distEnd);
        }
        for (uint256 i = 0; i < bLen; ++i) {
            configs[sLen + i] = _buildConfig(borrowerAssets[i], borrowerRate, distEnd);
        }

        IRewardsController(rewardsController).configureAssets(configs);
        _recordRates(epoch, supplierRate, borrowerRate);

        emit RewardsConfiguredSplit(supplierAssets, borrowerAssets, supplierRate, borrowerRate, distEnd);
    }

    function _distributeEpochEmission(uint256 epoch) internal {
        if (rewardsController == address(0)) revert ZeroAddress();
        uint16 splitBps = strategy.emissionSplitBps();
        if (splitBps > 10_000) revert InvalidSplit();
        uint256 totalEmission = vault.pullForEpoch(epoch, rewardsController);
        uint256 supplierAmount = (totalEmission * splitBps) / 10000;
        uint256 borrowerAmount = totalEmission - supplierAmount;

        emit EpochEmissionDistributed(epoch, supplierAmount, borrowerAmount);
    }

    function maybeDistributeEpoch(uint256 epoch) external onlyRewardsController returns (bool distributed) {
        if (vault.epochClaimed(epoch)) {
            return false;
        }

        if (vault.epochEmission(epoch) == 0) {
            return false;
        }
        _distributeEpochEmission(epoch);
        return true;
    }

    function updateEmissionWithRollover(uint256 epoch, uint256 rolloverAmount) external onlyRewardsController {
        if (rewardsController == address(0)) revert ZeroAddress();

        if (rolloverAmount > 0) {
            appliedRolloverForEpoch[epoch] = rolloverAmount;
        }

        uint256 storedRollover = appliedRolloverForEpoch[epoch];
        if (storedRollover == 0) return;

        _recalculateEmissionRate(epoch);

        uint256 baseEmission = vault.epochEmission(epoch);
        emit EmissionRateUpdated(epoch, baseEmission, storedRollover, 0);
    }

    function _recalculateEmissionRate(uint256 epoch) internal {
        uint256 rollover = appliedRolloverForEpoch[epoch];
        uint256 baseEmission = vault.epochEmission(epoch);
        uint256 totalEmission = baseEmission + rollover;
        _applyBudgetToRemainingEpoch(epoch, totalEmission);
    }

    function _captureAccrual(uint256 epoch) internal {
        EpochAccrual storage acc = _epochAccrual[epoch];
        uint256 epochStart = EpochConfig.start(epoch);
        uint256 nowTs = block.timestamp;
        uint256 from = acc.lastUpdateTs == 0 ? epochStart : acc.lastUpdateTs;
        if (nowTs > from) {
            uint256 dt = nowTs - from;
            epochAccrued[epoch] += uint256(acc.supplierRate) * dt * _supplierAssets.length + uint256(acc.borrowerRate)
            * dt * _borrowerAssets.length;
        }
        acc.lastUpdateTs = uint64(nowTs);
    }

    function _recordRates(uint256 epoch, uint88 supplierRate_, uint88 borrowerRate_) internal {
        EpochAccrual storage acc = _epochAccrual[epoch];
        acc.supplierRate = supplierRate_;
        acc.borrowerRate = borrowerRate_;
    }

    function _budgetedRates(uint256 epoch, uint256 totalBudget)
        internal
        view
        returns (uint88 supplierRate_, uint88 borrowerRate_)
    {
        uint256 numSupplier = _supplierAssets.length;
        uint256 numBorrower = _borrowerAssets.length;
        if (numSupplier + numBorrower == 0) return (0, 0);

        uint256 epochEnd = EpochConfig.end(epoch);
        uint256 remainingTime = block.timestamp < epochEnd ? epochEnd - block.timestamp : 0;
        if (remainingTime == 0) return (0, 0);

        uint256 accrued = epochAccrued[epoch];
        uint256 remaining = totalBudget > accrued ? totalBudget - accrued : 0;
        if (remaining == 0) return (0, 0);

        uint16 splitBps = strategy.emissionSplitBps();
        if (splitBps > 10_000) revert InvalidSplit();
        uint256 supplierRemain = (remaining * splitBps) / 10000;
        uint256 borrowerRemain = remaining - supplierRemain;

        supplierRate_ = numSupplier > 0 ? SafeCast.toUint88(supplierRemain / remainingTime / numSupplier) : 0;
        borrowerRate_ = numBorrower > 0 ? SafeCast.toUint88(borrowerRemain / remainingTime / numBorrower) : 0;
    }

    function _applyBudgetToRemainingEpoch(uint256 epoch, uint256 totalBudget) internal {
        if (epoch != current()) return;
        _captureAccrual(epoch);
        (uint88 sRate, uint88 bRate) = _budgetedRates(epoch, totalBudget);
        _recordRates(epoch, sRate, bRate);
        _setEmissionRateForGroup(_supplierAssets, sRate);
        _setEmissionRateForGroup(_borrowerAssets, bRate);
    }

    function _setEmissionRateForGroup(address[] storage assets, uint88 rate) internal {
        address[] memory rewards = new address[](1);
        rewards[0] = kskdToken;
        uint88[] memory rates = new uint88[](1);
        rates[0] = rate;

        for (uint256 i = 0; i < assets.length; ++i) {
            IRewardsDistributor(rewardsController).setEmissionPerSecond(assets[i], rewards, rates);
        }
    }

    function _zeroRemovedAssets(address[] calldata supplierAssets, address[] calldata borrowerAssets) internal {
        for (uint256 i; i < _supplierAssets.length; ++i) {
            if (!_contains(supplierAssets, _supplierAssets[i]) && !_contains(borrowerAssets, _supplierAssets[i])) {
                _setEmissionRate(_supplierAssets[i], 0);
            }
        }
        for (uint256 i; i < _borrowerAssets.length; ++i) {
            if (!_contains(supplierAssets, _borrowerAssets[i]) && !_contains(borrowerAssets, _borrowerAssets[i])) {
                _setEmissionRate(_borrowerAssets[i], 0);
            }
        }
    }

    function _contains(address[] calldata assets, address asset) internal pure returns (bool) {
        for (uint256 i; i < assets.length; ++i) {
            if (assets[i] == asset) return true;
        }
        return false;
    }

    function _setEmissionRate(address asset, uint88 rate) internal {
        address[] memory rewards = new address[](1);
        rewards[0] = kskdToken;
        uint88[] memory rates = new uint88[](1);
        rates[0] = rate;
        IRewardsDistributor(rewardsController).setEmissionPerSecond(asset, rewards, rates);
    }

    function _validateAssetSet(address[] calldata supplierAssets, address[] calldata borrowerAssets) internal pure {
        for (uint256 i; i < supplierAssets.length; ++i) {
            if (supplierAssets[i] == address(0)) revert ZeroAddress();
            for (uint256 j = i + 1; j < supplierAssets.length; ++j) {
                if (supplierAssets[i] == supplierAssets[j]) revert DuplicateAsset(supplierAssets[i]);
            }
            for (uint256 j; j < borrowerAssets.length; ++j) {
                if (supplierAssets[i] == borrowerAssets[j]) revert DuplicateAsset(supplierAssets[i]);
            }
        }
        for (uint256 i; i < borrowerAssets.length; ++i) {
            if (borrowerAssets[i] == address(0)) revert ZeroAddress();
            for (uint256 j = i + 1; j < borrowerAssets.length; ++j) {
                if (borrowerAssets[i] == borrowerAssets[j]) revert DuplicateAsset(borrowerAssets[i]);
            }
        }
    }

    function _buildConfig(address asset, uint88 rate, uint32 distEnd)
        internal
        view
        returns (RewardsDataTypes.RewardsConfigInput memory)
    {
        return RewardsDataTypes.RewardsConfigInput({
            emissionPerSecond: rate,
            totalSupply: 0,
            distributionEnd: distEnd,
            asset: asset,
            reward: kskdToken,
            transferStrategy: ITransferStrategyBase(address(0)),
            rewardOracle: AggregatorInterface(address(0))
        });
    }

    function isEpochDistributed(uint256 epoch) external view returns (bool) {
        return vault.epochClaimed(epoch);
    }

    function emissionSplitBps() external view returns (uint16) {
        return strategy.emissionSplitBps();
    }

    function _setRewardsController(address rewardsController_) internal {
        if (rewardsController_ == address(0)) revert ZeroAddress();

        address oldRewardsController = rewardsController;
        rewardsController = rewardsController_;

        emit RewardsControllerSet(oldRewardsController, rewardsController_);
    }
}
