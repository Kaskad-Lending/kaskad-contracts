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
import {ITransferStrategyBase} from "@aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {AggregatorInterface} from "@aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";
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

    address public rewardsController;
    KSKDEmissionVault public immutable vault;
    address public immutable kskdToken;
    IKaskadStrategy public immutable strategy;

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

    /// @notice Configure reward distribution for assets
    /// @dev Only callable by governor/admin
    function configureAssets(
        address[] calldata assets
    ) external onlyRole(GOVERNOR_ROLE) {
        if (rewardsController == address(0)) revert ZeroAddress();
        if (assets.length == 0) return;

        uint256 epochEmission = vault.epochEmission(current());
        if (epochEmission == 0) return;

        uint88 emissionPerSecond = uint88(
            epochEmission / DURATION / assets.length
        );
        uint32 distributionEnd = uint32(end(current() + 12));

        RewardsDataTypes.RewardsConfigInput[]
            memory configs = new RewardsDataTypes.RewardsConfigInput[](
                assets.length
            );

        for (uint256 i = 0; i < assets.length; i++) {
            configs[i] = RewardsDataTypes.RewardsConfigInput({
                emissionPerSecond: emissionPerSecond,
                totalSupply: 0,
                distributionEnd: distributionEnd,
                asset: assets[i],
                reward: kskdToken,
                transferStrategy: ITransferStrategyBase(address(0)),
                rewardOracle: AggregatorInterface(address(0))
            });
        }

        IRewardsController(rewardsController).configureAssets(configs);
        emit RewardsConfigured(assets, emissionPerSecond, distributionEnd);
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
    function maybeDistributeEpoch(
        uint256 epoch
    ) external onlyRole(DISTRIBUTOR_ROLE) returns (bool distributed) {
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

    /// @notice Check if epoch emission was already distributed
    function isEpochDistributed(uint256 epoch) external view returns (bool) {
        return vault.epochClaimed(epoch);
    }

    /// @notice Get current emission split from Strategy
    /// @dev emissionSplitBps is now managed by Strategy, not EmissionManager
    function emissionSplitBps() external view returns (uint16) {
        return strategy.emissionSplitBps();
    }
}
