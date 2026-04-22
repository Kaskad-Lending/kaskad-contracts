// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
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
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";

/// @title EmissionManager
/// @notice Manages KSKD reward emission rates with supplier/borrower split, rollover, and GrowthPool boost.
/// @dev FIX Issue #32: GrowthPool boost no longer double-counted. Both notifyGrowthPoolReward
///      and updateEmissionWithRollover use a shared idempotent _recalculateEmissionRate.
contract EmissionManager is Initializable, AccessControl, DecisionParams, IEmissionManager, EpochConfig {
    bytes32 public constant GOVERNOR_ROLE = keccak256("GOVERNOR_ROLE");
    bytes32 public constant DISTRIBUTOR_ROLE = keccak256("DISTRIBUTOR_ROLE");
    bytes32 public constant GROWTH_POOL_ROLE = keccak256("GROWTH_POOL_ROLE");

    // Events
    event EmissionRateUpdated(
        uint256 indexed epoch, uint256 baseEmission, uint256 additionalAmount, uint88 supplierRate
    );
    event GrowthPoolBoostApplied(uint256 indexed epoch, uint256 amount, uint88 supplierAdditionalRate);
    event RewardsConfiguredSplit(
        address[] supplierAssets, address[] borrowerAssets, uint88 supplierRate, uint88 borrowerRate, uint32 distEnd
    );

    address public rewardsController;
    KSKDEmissionVault public immutable vault;
    address public immutable kskdToken;
    mapping(uint256 => uint256) public growthBoostForEpoch;
    /// @notice FIX #32: Stores the rollover amount applied to each epoch so that
    ///         notifyGrowthPoolReward can reuse it when recalculating the rate.
    mapping(uint256 => uint256) public appliedRolloverForEpoch;
    IKaskadStrategy public immutable strategy;

    /// @notice Stored supplier assets (aTokens) — set by configureAssets
    address[] internal _supplierAssets;
    /// @notice Stored borrower assets (debtTokens) — set by configureAssets
    address[] internal _borrowerAssets;

    /// @notice FIX M3: per-epoch accrual tracking enables budget-aware rate
    ///         recalculation — new rate = (budget - alreadyAccrued) / remainingTime,
    ///         preserving total distribution across mid-epoch rate changes.
    struct EpochAccrual {
        uint64 lastUpdateTs;
        uint88 supplierRate;
        uint88 borrowerRate;
    }
    mapping(uint256 => EpochAccrual) internal _epochAccrual;
    /// @notice Cumulative tokens accrued in the epoch up to `lastUpdateTs`
    mapping(uint256 => uint256) public epochAccrued;

    constructor(
        address governor,
        KSKDEmissionVault vault_,
        address strategy_,
        address kskdToken_,
        uint256 epochStartTimestamp,
        uint256 epochDuration
    ) DecisionParams() EpochConfig(epochStartTimestamp, epochDuration) {
        if (governor == address(0)) revert ZeroAddress();
        if (address(vault_) == address(0)) revert ZeroAddress();
        if (strategy_ == address(0)) revert ZeroAddress();
        if (kskdToken_ == address(0)) revert ZeroAddress();

        vault = vault_;
        strategy = IKaskadStrategy(strategy_);
        kskdToken = kskdToken_;

        _grantRole(DEFAULT_ADMIN_ROLE, governor);
        _grantRole(GOVERNOR_ROLE, governor);
    }

    /// @notice Initialize with rewards controller (one-time)
    function initialize(address rewardsController_) external initializer {
        if (rewardsController_ == address(0)) revert ZeroAddress();
        rewardsController = rewardsController_;
    }

    /// @notice Legacy single-array configureAssets — reverts with migration message
    /// @dev Kept for IEmissionManager interface compatibility. Use configureAssets(supplier, borrower) instead.
    function configureAssets(address[] calldata) external override onlyRole(GOVERNOR_ROLE) {
        revert("Use configureAssets(supplier, borrower)");
    }

    /// @notice Configure reward distribution for supplier and borrower assets
    /// @dev Applies emissionSplitBps: supplierAssets get splitBps%, borrowerAssets get (10000-splitBps)%
    /// @dev FIX M3: rates are computed from the REMAINING epoch time and the
    ///      unaccrued portion of the budget so mid-epoch (re)configuration
    ///      distributes exactly `base + rollover + boost` across the epoch.
    function configureAssets(address[] calldata supplierAssets, address[] calldata borrowerAssets)
        external
        onlyRole(GOVERNOR_ROLE)
    {
        if (rewardsController == address(0)) revert ZeroAddress();

        uint256 epoch = current();

        // Capture accrual under any prior rates before replacing the asset set
        _captureAccrual(epoch);

        _supplierAssets = supplierAssets;
        _borrowerAssets = borrowerAssets;

        uint256 sLen = supplierAssets.length;
        uint256 bLen = borrowerAssets.length;
        uint256 totalLen = sLen + bLen;
        if (totalLen == 0) return;

        uint256 totalEmission = vault.epochEmission(epoch) + appliedRolloverForEpoch[epoch] + growthBoostForEpoch[epoch];
        if (totalEmission == 0) return;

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

    /// @notice Distribute epoch emission to RewardsController
    function _distributeEpochEmission(uint256 epoch) internal {
        if (rewardsController == address(0)) revert ZeroAddress();
        uint256 totalEmission = vault.pullForEpoch(epoch, rewardsController);

        uint16 splitBps = strategy.emissionSplitBps();
        uint256 supplierAmount = (totalEmission * splitBps) / 10000;
        uint256 borrowerAmount = totalEmission - supplierAmount;

        emit EpochEmissionDistributed(epoch, supplierAmount, borrowerAmount);
    }

    /// @notice Distribute epoch emission if not already distributed
    /// @param epoch The epoch to distribute
    /// @return distributed True if distribution happened, false if already distributed
    function maybeDistributeEpoch(uint256 epoch) external onlyRole(DISTRIBUTOR_ROLE) returns (bool distributed) {
        if (vault.epochClaimed(epoch)) {
            return false;
        }
        // Skip epochs with zero emission (e.g., after epoch 34)
        if (vault.epochEmission(epoch) == 0) {
            return false;
        }
        _distributeEpochEmission(epoch);
        return true;
    }

    /// @notice Recalculate emissionPerSecond for `epoch` including rollover + growth boost.
    /// @param rolloverAmount Caller-provided CUMULATIVE rollover for `epoch`.
    ///        Pass 0 to refresh rates using the previously stored rollover
    ///        (e.g. when only the growth boost changed).
    /// @dev FIX M2: callers must pass the cumulative rollover so
    ///      `appliedRolloverForEpoch` tracks the true total.
    function updateEmissionWithRollover(uint256 epoch, uint256 rolloverAmount) external onlyRole(DISTRIBUTOR_ROLE) {
        if (rewardsController == address(0)) revert ZeroAddress();

        if (rolloverAmount > 0) {
            appliedRolloverForEpoch[epoch] = rolloverAmount;
        }

        uint256 storedRollover = appliedRolloverForEpoch[epoch];
        uint256 growthBoost = growthBoostForEpoch[epoch];
        if (storedRollover == 0 && growthBoost == 0) return;

        _recalculateEmissionRate(epoch);

        uint256 baseEmission = vault.epochEmission(epoch);
        emit EmissionRateUpdated(epoch, baseEmission, storedRollover + growthBoost, 0);
    }

    /// @notice Notify EmissionManager that GrowthPool has sent tokens to RewardsController
    /// @dev FIX #32: absolute rate replacement (no incremental accumulation).
    /// @dev FIX M3: via `_applyBudgetToRemainingEpoch`, the new rate is scaled
    ///      over the REMAINING epoch time after accounting for already-accrued
    ///      emissions, so the full boost is distributed within the epoch.
    function notifyGrowthPoolReward(uint256 amount) external onlyRole(GROWTH_POOL_ROLE) {
        if (rewardsController == address(0)) revert ZeroAddress();
        if (amount == 0) return;

        uint256 epoch = current();
        growthBoostForEpoch[epoch] += amount;

        _recalculateEmissionRate(epoch);

        emit GrowthPoolBoostApplied(epoch, amount, 0);
    }

    /// @notice Reapply budget-aware rate for `epoch` using stored rollover + boost.
    /// @dev FIX M3: delegates to `_applyBudgetToRemainingEpoch`, which snapshots
    ///      already-accrued emissions and scales the remaining budget over the
    ///      remaining epoch time.
    function _recalculateEmissionRate(uint256 epoch) internal {
        uint256 rollover = appliedRolloverForEpoch[epoch];
        uint256 growthBoost = growthBoostForEpoch[epoch];
        uint256 baseEmission = vault.epochEmission(epoch);
        uint256 totalEmission = baseEmission + rollover + growthBoost;
        _applyBudgetToRemainingEpoch(epoch, totalEmission);
    }

    /// @notice Capture any accrual under the currently-recorded rates into
    ///         `epochAccrued` and advance `lastUpdateTs`. Safe to call
    ///         before overwriting rates.
    function _captureAccrual(uint256 epoch) internal {
        EpochAccrual storage acc = _epochAccrual[epoch];
        uint256 epochStart = EpochConfig.start(epoch);
        uint256 epochEnd = EpochConfig.end(epoch);
        uint256 nowTs = block.timestamp > epochEnd ? epochEnd : block.timestamp;
        uint256 from = acc.lastUpdateTs == 0 ? epochStart : acc.lastUpdateTs;
        if (nowTs > from) {
            uint256 dt = nowTs - from;
            epochAccrued[epoch] += uint256(acc.supplierRate) * dt * _supplierAssets.length + uint256(acc.borrowerRate)
            * dt * _borrowerAssets.length;
        }
        acc.lastUpdateTs = uint64(nowTs);
    }

    /// @notice Record the freshly-set rates so future `_captureAccrual` calls
    ///         attribute the correct amount.
    function _recordRates(uint256 epoch, uint88 supplierRate_, uint88 borrowerRate_) internal {
        EpochAccrual storage acc = _epochAccrual[epoch];
        acc.supplierRate = supplierRate_;
        acc.borrowerRate = borrowerRate_;
    }

    /// @notice Compute per-asset rates that distribute `totalBudget - accrued`
    ///         over the remaining epoch time. Returns zero rates when either
    ///         no time remains or the budget is already fully accrued.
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
        uint256 supplierRemain = (remaining * splitBps) / 10000;
        uint256 borrowerRemain = remaining - supplierRemain;

        supplierRate_ = numSupplier > 0 ? uint88(supplierRemain / remainingTime / numSupplier) : 0;
        borrowerRate_ = numBorrower > 0 ? uint88(borrowerRemain / remainingTime / numBorrower) : 0;
    }

    /// @notice End-to-end: capture accrual, compute budget-aware rates, push
    ///         them to the RewardsController, and record them for future accrual.
    /// @dev FIX SA1: bookkeeping (accrual + recorded rates) and the rate push
    ///      BOTH apply only to the live epoch. For past/future `epoch` this
    ///      is a no-op.
    ///      - If we pushed rates only for current but still recorded
    ///        bookkeeping for a future epoch, the next `_captureAccrual` once
    ///        that epoch became live would count PHANTOM accrual (rate × dt
    ///        under a rate that was never actually pushed to Aave), shrinking
    ///        the remaining budget and under-distributing.
    ///      - For past epochs, no rate can be applied any more, so touching
    ///        bookkeeping is pointless.
    function _applyBudgetToRemainingEpoch(uint256 epoch, uint256 totalBudget) internal {
        if (epoch != current()) return;
        _captureAccrual(epoch);
        (uint88 sRate, uint88 bRate) = _budgetedRates(epoch, totalBudget);
        _recordRates(epoch, sRate, bRate);
        _setEmissionRateForGroup(_supplierAssets, sRate);
        _setEmissionRateForGroup(_borrowerAssets, bRate);
    }

    /// @notice Set absolute emission rate for a group of assets
    function _setEmissionRateForGroup(address[] storage assets, uint88 rate) internal {
        address[] memory rewards = new address[](1);
        rewards[0] = kskdToken;
        uint88[] memory rates = new uint88[](1);
        rates[0] = rate;

        for (uint256 i = 0; i < assets.length; ++i) {
            IRewardsDistributor(rewardsController).setEmissionPerSecond(assets[i], rewards, rates);
        }
    }

    /// @notice Build a RewardsConfigInput struct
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

    /// @notice Check if epoch emission was already distributed
    function isEpochDistributed(uint256 epoch) external view returns (bool) {
        return vault.epochClaimed(epoch);
    }

    /// @notice Get current emission split from Strategy
    /// @dev emissionSplitBps is now managed by Strategy, not EmissionManager
    function emissionSplitBps() external view returns (uint16) {
        return strategy.emissionSplitBps();
    }

    /// @notice Get stored supplier assets
    function getSupplierAssets() external view returns (address[] memory) {
        return _supplierAssets;
    }

    /// @notice Get stored borrower assets
    function getBorrowerAssets() external view returns (address[] memory) {
        return _borrowerAssets;
    }
}
