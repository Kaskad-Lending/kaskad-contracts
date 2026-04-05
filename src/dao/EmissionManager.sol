// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {
    Initializable
} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {KSKDEmissionVault} from "./KSKDEmissionVault.sol";
import {IEmissionManager} from "../interfaces/IEmissionManager.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";
import {DecisionParams} from "../utils/DecisionParams.sol";
import {
    RewardsDataTypes
} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {
    IRewardsController
} from "@aave-v3-origin/src/contracts/rewards/interfaces/IRewardsController.sol";
import {
    IRewardsDistributor
} from "@aave-v3-origin/src/contracts/rewards/interfaces/IRewardsDistributor.sol";
import {
    ITransferStrategyBase
} from "@aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {
    AggregatorInterface
} from "@aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";

contract EmissionManager is
    Initializable,
    AccessControl,
    DecisionParams,
    IEmissionManager,
    EpochConfig
{
    bytes32 public constant GOVERNOR_ROLE = keccak256("GOVERNOR_ROLE");

    bytes32 public constant DISTRIBUTOR_ROLE = keccak256("DISTRIBUTOR_ROLE");
    bytes32 public constant GROWTH_POOL_ROLE = keccak256("GROWTH_POOL_ROLE");

    /// @notice Accumulated GrowthPool boost per epoch
    mapping(uint256 => uint256) public growthBoostForEpoch;
    /// @notice FIX #32: Stores the rollover amount applied to each epoch so that
    ///         notifyGrowthPoolReward can reuse it when recalculating the rate.
    mapping(uint256 => uint256) public appliedRolloverForEpoch;

    address public rewardsController;
    KSKDEmissionVault public immutable vault;
    address public immutable kskdToken;
    IKaskadStrategy public immutable strategy;

    /// @notice Stored supplier assets (aTokens) — set by configureAssets
    address[] internal _supplierAssets;
    /// @notice Stored borrower assets (debtTokens) — set by configureAssets
    address[] internal _borrowerAssets;

    constructor(
        address governor,
        KSKDEmissionVault vault_,
        address strategy_,
        address kskdToken_,
        uint256 epochStartTimestamp
    ) DecisionParams() EpochConfig(epochStartTimestamp) {
        if (governor == address(0)) {
            revert ZeroAddress();
        }
        if (address(vault_) == address(0)) {
            revert ZeroAddress();
        }
        if (strategy_ == address(0)) {
            revert ZeroAddress();
        }
        if (kskdToken_ == address(0)) {
            revert ZeroAddress();
        }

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

    /// @notice Configure reward distribution for supplier and borrower assets
    /// @dev Applies emissionSplitBps: supplierAssets get splitBps%, borrowerAssets get (10000-splitBps)%
    function configureAssets(
        address[] calldata supplierAssets,
        address[] calldata borrowerAssets
    ) external onlyRole(GOVERNOR_ROLE) {
        if (rewardsController == address(0)) revert ZeroAddress();

        // Store arrays for use by rollover/boost functions
        _supplierAssets = supplierAssets;
        _borrowerAssets = borrowerAssets;

        uint256 sLen = supplierAssets.length;
        uint256 bLen = borrowerAssets.length;
        if (sLen + bLen == 0) return;

        uint256 epochEmission = vault.epochEmission(current());
        if (epochEmission == 0) return;

        uint88 supplierRate;
        uint88 borrowerRate;
        {
            uint16 splitBps = strategy.emissionSplitBps();
            uint256 supplierTotal = (epochEmission * splitBps) / 10000;
            uint256 borrowerTotal = epochEmission - supplierTotal;
            supplierRate = sLen > 0
                ? uint88(supplierTotal / DURATION / sLen)
                : 0;
            borrowerRate = bLen > 0
                ? uint88(borrowerTotal / DURATION / bLen)
                : 0;
        }

        uint32 distEnd = uint32(end(current() + 12));

        RewardsDataTypes.RewardsConfigInput[]
            memory configs = new RewardsDataTypes.RewardsConfigInput[](
                sLen + bLen
            );

        for (uint256 i = 0; i < sLen; ++i) {
            configs[i] = _buildConfig(supplierAssets[i], supplierRate, distEnd);
        }
        for (uint256 i = 0; i < bLen; ++i) {
            configs[sLen + i] = _buildConfig(
                borrowerAssets[i],
                borrowerRate,
                distEnd
            );
        }

        IRewardsController(rewardsController).configureAssets(configs);
        emit RewardsConfigured(
            supplierAssets,
            borrowerAssets,
            supplierRate,
            borrowerRate,
            distEnd
        );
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
    function maybeDistributeEpoch(
        uint256 epoch
    ) external onlyRole(DISTRIBUTOR_ROLE) returns (bool distributed) {
        if (vault.epochClaimed(epoch)) {
            return false;
        }
        if (vault.epochEmission(epoch) == 0) {
            return false;
        }
        _distributeEpochEmission(epoch);
        return true;
    }

    /// @notice Recalculate emissionPerSecond for current epoch including rollover + growth boost
    /// @dev FIX #32: Stores rollover for reuse by notifyGrowthPoolReward, then delegates
    ///      to shared _recalculateEmissionRate.
    function updateEmissionWithRollover(
        uint256 epoch,
        uint256 rolloverAmount
    ) external onlyRole(DISTRIBUTOR_ROLE) {
        if (rewardsController == address(0)) revert ZeroAddress();

        // Persist rollover so notifyGrowthPoolReward can include it later
        if (rolloverAmount > 0) {
            appliedRolloverForEpoch[epoch] = rolloverAmount;
        }

        uint256 growthBoost = growthBoostForEpoch[epoch];
        if (rolloverAmount == 0 && growthBoost == 0) return;

        _recalculateEmissionRate(epoch, rolloverAmount);

        uint256 baseEmission = vault.epochEmission(epoch);
        emit EmissionRateUpdated(
            epoch,
            baseEmission,
            rolloverAmount + growthBoost,
            0
        );
    }

    /// @notice Notify EmissionManager that GrowthPool has sent tokens to RewardsController
    /// @dev FIX #32: Only records the boost amount and recalculates the absolute rate.
    ///      No longer applies an incremental rate via _addRateToAssets — this was the
    ///      source of the double-counting bug reported by the auditor.
    function notifyGrowthPoolReward(
        uint256 amount
    ) external onlyRole(GROWTH_POOL_ROLE) {
        if (rewardsController == address(0)) revert ZeroAddress();
        if (amount == 0) return;

        uint256 epoch = current();
        growthBoostForEpoch[epoch] += amount;

        // Recalculate absolute rate using stored rollover (may be 0 if rollover
        // hasn't been applied yet for this epoch — that is correct).
        _recalculateEmissionRate(epoch, appliedRolloverForEpoch[epoch]);

        emit GrowthPoolBoostApplied(epoch, amount, 0);
    }

    /// @notice FIX #32: Shared idempotent rate recalculation
    /// @dev Uses _setEmissionRateForGroup (absolute replacement), so repeated calls
    ///      with the same inputs produce the same result — safe to call from both
    ///      updateEmissionWithRollover and notifyGrowthPoolReward.
    function _recalculateEmissionRate(
        uint256 epoch,
        uint256 rolloverAmount
    ) internal {
        uint256 growthBoost = growthBoostForEpoch[epoch];
        uint256 baseEmission = vault.epochEmission(epoch);
        uint256 totalEmission = baseEmission + rolloverAmount + growthBoost;

        uint256 numSupplier = _supplierAssets.length;
        uint256 numBorrower = _borrowerAssets.length;
        if (numSupplier + numBorrower == 0) return;

        uint16 splitBps = strategy.emissionSplitBps();
        uint256 supplierTotal = (totalEmission * splitBps) / 10000;
        uint256 borrowerTotal = totalEmission - supplierTotal;

        uint88 supplierRate = numSupplier > 0
            ? uint88(supplierTotal / DURATION / numSupplier)
            : 0;
        uint88 borrowerRate = numBorrower > 0
            ? uint88(borrowerTotal / DURATION / numBorrower)
            : 0;

        _setEmissionRateForGroup(_supplierAssets, supplierRate);
        _setEmissionRateForGroup(_borrowerAssets, borrowerRate);
    }

    /// @notice Set absolute emission rate for a group of assets
    function _setEmissionRateForGroup(
        address[] storage assets,
        uint88 rate
    ) internal {
        address[] memory rewards = new address[](1);
        rewards[0] = kskdToken;
        uint88[] memory rates = new uint88[](1);
        rates[0] = rate;

        for (uint256 i = 0; i < assets.length; ++i) {
            IRewardsDistributor(rewardsController).setEmissionPerSecond(
                assets[i],
                rewards,
                rates
            );
        }
    }

    /// @notice Add rate to current emission rate for a group of assets
    function _addRateToAssets(
        address[] storage assets,
        uint88 additionalRate
    ) internal {
        if (additionalRate == 0) return;

        for (uint256 i = 0; i < assets.length; ++i) {
            (, uint256 currentRate, , ) = IRewardsDistributor(rewardsController)
                .getRewardsData(assets[i], kskdToken);

            uint88 newRate = uint88(currentRate) + additionalRate;

            address[] memory rewards = new address[](1);
            rewards[0] = kskdToken;
            uint88[] memory rates = new uint88[](1);
            rates[0] = newRate;

            IRewardsDistributor(rewardsController).setEmissionPerSecond(
                assets[i],
                rewards,
                rates
            );
        }
    }

    /// @notice Build a RewardsConfigInput struct
    function _buildConfig(
        address asset,
        uint88 rate,
        uint32 distEnd
    ) internal view returns (RewardsDataTypes.RewardsConfigInput memory) {
        return
            RewardsDataTypes.RewardsConfigInput({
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
