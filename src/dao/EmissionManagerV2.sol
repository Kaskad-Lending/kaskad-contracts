// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {KSKDEmissionVault} from "./KSKDEmissionVault.sol";
import {IEmissionManager} from "../interfaces/IEmissionManager.sol";
import {IKaskadStrategy} from "../interfaces/IKaskadStrategy.sol";
import {DecisionParams} from "../utils/DecisionParams.sol";
import {RewardsDataTypes} from "@aave-v3-origin/src/contracts/rewards/libraries/RewardsDataTypes.sol";
import {IRewardsController} from "@aave-v3-origin/src/contracts/rewards/interfaces/IRewardsController.sol";
import {IRewardsDistributor} from "@aave-v3-origin/src/contracts/rewards/interfaces/IRewardsDistributor.sol";
import {ITransferStrategyBase} from "@aave-v3-origin/src/contracts/rewards/interfaces/ITransferStrategyBase.sol";
import {AggregatorInterface} from "@aave-v3-origin/src/contracts/dependencies/chainlink/AggregatorInterface.sol";
import {IAaveOracle} from "@aave-v3-origin/src/contracts/interfaces/IAaveOracle.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";

interface IUnderlyingToken {
    function UNDERLYING_ASSET_ADDRESS() external view returns (address);
}

interface IERC20Decimals {
    function decimals() external view returns (uint8);
}

contract EmissionManagerV2 is Initializable, Ownable2Step, DecisionParams, IEmissionManager, EpochConfig {
    event EmissionRateUpdated(
        uint256 indexed epoch, uint256 baseEmission, uint256 additionalAmount, uint88 supplierRate
    );
    event StrategySet(address indexed oldStrategy, address indexed newStrategy);
    event OracleSet(address indexed oldOracle, address indexed newOracle);
    event RewardsConfiguredWeighted(
        address[] supplierAssets, address[] borrowerAssets, uint88[] supplierRates, uint88[] borrowerRates, uint32 distEnd
    );
    event WeightsRefreshed(uint256 indexed epoch, uint256 supplierTvl, uint256 borrowerTvl);
    event RewardsControllerSet(address indexed oldRewardsController, address indexed newRewardsController);
    event BudgetOverrideSet(uint256 indexed epoch, uint256 amount);
    event RefreshCooldownSet(uint32 cooldown);

    address public rewardsController;
    KSKDEmissionVault public immutable vault;
    address public immutable kskdToken;

    IAaveOracle public oracle;
    IKaskadStrategy public strategy;
    mapping(uint256 => uint256) public appliedRolloverForEpoch;

    mapping(uint256 => uint256) public budgetOverride;

    address[] internal _supplierAssets;
    address[] internal _borrowerAssets;

    struct AssetMeta {
        address underlying;
        uint8 decimals;
    }
    mapping(address => AssetMeta) public assetMeta;

    struct EpochAccrual {
        uint64 lastUpdateTs;
        uint128 aggregateRatePerSec;
    }
    mapping(uint256 => EpochAccrual) internal _epochAccrual;
    mapping(uint256 => uint256) public epochAccrued;

    uint32 public refreshCooldown = 1 days;
    uint64 public lastRefreshTs;

    error DuplicateAsset(address asset);
    error UnauthorizedCaller();
    error LegacyConfigureAssetsDisabled();
    error RefreshOnCooldown(uint64 readyAt);
    error NoAssetsConfigured();

    modifier onlyRewardsController() {
        if (msg.sender != rewardsController) revert UnauthorizedCaller();
        _;
    }

    constructor(
        address admin,
        KSKDEmissionVault vault_,
        address strategy_,
        address kskdToken_,
        address oracle_,
        uint256 epochStartTimestamp,
        uint256 epochDuration
    ) Ownable(admin) DecisionParams() EpochConfig(epochStartTimestamp, epochDuration) {
        if (admin == address(0)) revert ZeroAddress();
        if (address(vault_) == address(0)) revert ZeroAddress();
        if (strategy_ == address(0)) revert ZeroAddress();
        if (kskdToken_ == address(0)) revert ZeroAddress();
        if (oracle_ == address(0)) revert ZeroAddress();

        vault = vault_;
        strategy = IKaskadStrategy(strategy_);
        kskdToken = kskdToken_;
        oracle = IAaveOracle(oracle_);
    }

    function initialize(address rewardsController_) external initializer {
        _setRewardsController(rewardsController_);
    }

    function setRewardsController(address rewardsController_) external onlyOwner {
        _setRewardsController(rewardsController_);
    }

    function setStrategy(address strategy_) external onlyOwner {
        if (strategy_ == address(0)) revert ZeroAddress();
        emit StrategySet(address(strategy), strategy_);
        strategy = IKaskadStrategy(strategy_);
    }

    function setOracle(address oracle_) external onlyOwner {
        if (oracle_ == address(0)) revert ZeroAddress();
        emit OracleSet(address(oracle), oracle_);
        oracle = IAaveOracle(oracle_);
    }

    function setBudgetOverride(uint256 epoch, uint256 amount) external onlyOwner {
        budgetOverride[epoch] = amount;
        emit BudgetOverrideSet(epoch, amount);
        _recalculateEmissionRate(epoch);
    }

    function setRefreshCooldown(uint32 cooldown) external onlyOwner {
        refreshCooldown = cooldown;
        emit RefreshCooldownSet(cooldown);
    }

    function configureAssets(address[] calldata) external override {
        revert LegacyConfigureAssetsDisabled();
    }

    function configureAssets(address[] calldata supplierAssets_, address[] calldata borrowerAssets_)
        external
        onlyOwner
    {
        if (rewardsController == address(0)) revert ZeroAddress();
        _validateAssetSet(supplierAssets_, borrowerAssets_);

        uint256 epoch = current();
        _captureAccrual(epoch);
        _zeroRemovedAssets(supplierAssets_, borrowerAssets_);

        _supplierAssets = supplierAssets_;
        _borrowerAssets = borrowerAssets_;
        for (uint256 i = 0; i < supplierAssets_.length; ++i) _cacheMeta(supplierAssets_[i]);
        for (uint256 i = 0; i < borrowerAssets_.length; ++i) _cacheMeta(borrowerAssets_[i]);

        uint256 totalLen = supplierAssets_.length + borrowerAssets_.length;
        if (totalLen == 0) {
            _recordRates(epoch, 0);
            return;
        }

        (uint88[] memory sRates, uint88[] memory bRates, uint128 aggRate) =
            _weightedRates(epoch, _epochBudget(epoch));
        uint32 distEnd = uint32(end(epoch + 12));

        RewardsDataTypes.RewardsConfigInput[] memory configs =
            new RewardsDataTypes.RewardsConfigInput[](totalLen);
        for (uint256 i = 0; i < supplierAssets_.length; ++i) {
            configs[i] = _buildConfig(supplierAssets_[i], sRates[i], distEnd);
        }
        for (uint256 i = 0; i < borrowerAssets_.length; ++i) {
            configs[supplierAssets_.length + i] = _buildConfig(borrowerAssets_[i], bRates[i], distEnd);
        }

        IRewardsController(rewardsController).configureAssets(configs);
        _recordRates(epoch, aggRate);

        emit RewardsConfiguredWeighted(supplierAssets_, borrowerAssets_, sRates, bRates, distEnd);
    }

    function refreshWeights() external {
        uint64 readyAt = lastRefreshTs + refreshCooldown;
        if (block.timestamp < readyAt) revert RefreshOnCooldown(readyAt);
        if (_supplierAssets.length + _borrowerAssets.length == 0) revert NoAssetsConfigured();
        lastRefreshTs = uint64(block.timestamp);

        uint256 epoch = current();
        _applyBudgetToRemainingEpoch(epoch, _epochBudget(epoch));
        emit WeightsRefreshed(epoch, _groupTvl(_supplierAssets), _groupTvl(_borrowerAssets));
    }

    function maybeDistributeEpoch(uint256 epoch) external onlyRewardsController returns (bool distributed) {
        if (vault.epochClaimed(epoch)) return false;
        if (vault.epochEmission(epoch) == 0) return false;
        _distributeEpochEmission(epoch);
        return true;
    }

    function updateEmissionWithRollover(uint256 epoch, uint256 rolloverAmount) external onlyRewardsController {
        if (rewardsController == address(0)) revert ZeroAddress();

        if (rolloverAmount > 0) {
            appliedRolloverForEpoch[epoch] = rolloverAmount;
        }
        if (appliedRolloverForEpoch[epoch] == 0) return;

        _recalculateEmissionRate(epoch);
        emit EmissionRateUpdated(epoch, vault.epochEmission(epoch), appliedRolloverForEpoch[epoch], 0);
    }

    function isEpochDistributed(uint256 epoch) external view returns (bool) {
        return vault.epochClaimed(epoch);
    }

    function emissionSplitBps() external view returns (uint16) {
        return strategy.emissionSplitBps();
    }

    function groupTvl(bool supplierSide) external view returns (uint256) {
        return _groupTvl(supplierSide ? _supplierAssets : _borrowerAssets);
    }

    function assetTvl(address asset) external view returns (uint256) {
        return _assetTvl(asset);
    }

    function supplierAssets() external view returns (address[] memory) {
        return _supplierAssets;
    }

    function borrowerAssets() external view returns (address[] memory) {
        return _borrowerAssets;
    }

    function _distributeEpochEmission(uint256 epoch) internal {
        if (rewardsController == address(0)) revert ZeroAddress();
        uint16 splitBps = strategy.emissionSplitBps();
        if (splitBps > 10_000) revert InvalidSplit();
        uint256 totalEmission = vault.pullForEpoch(epoch, rewardsController);
        uint256 supplierAmount = (totalEmission * splitBps) / 10000;
        emit EpochEmissionDistributed(epoch, supplierAmount, totalEmission - supplierAmount);
    }

    function _epochBudget(uint256 epoch) internal view returns (uint256) {
        uint256 overridden = budgetOverride[epoch];
        uint256 base = overridden != 0 ? overridden : vault.epochEmission(epoch);
        return base + appliedRolloverForEpoch[epoch];
    }

    function _recalculateEmissionRate(uint256 epoch) internal {
        _applyBudgetToRemainingEpoch(epoch, _epochBudget(epoch));
    }

    function _captureAccrual(uint256 epoch) internal {
        EpochAccrual storage acc = _epochAccrual[epoch];
        uint256 epochStart = EpochConfig.start(epoch);
        uint256 from = acc.lastUpdateTs == 0 ? epochStart : acc.lastUpdateTs;
        if (block.timestamp > from) {
            epochAccrued[epoch] += uint256(acc.aggregateRatePerSec) * (block.timestamp - from);
        }
        acc.lastUpdateTs = uint64(block.timestamp);
    }

    function _recordRates(uint256 epoch, uint128 aggregateRatePerSec) internal {
        _epochAccrual[epoch].aggregateRatePerSec = aggregateRatePerSec;
    }

    function _weightedRates(uint256 epoch, uint256 totalBudget)
        internal
        view
        returns (uint88[] memory sRates, uint88[] memory bRates, uint128 aggRate)
    {
        uint256 nS = _supplierAssets.length;
        uint256 nB = _borrowerAssets.length;
        sRates = new uint88[](nS);
        bRates = new uint88[](nB);
        if (nS + nB == 0) return (sRates, bRates, 0);

        uint256 epochEnd = EpochConfig.end(epoch);
        if (block.timestamp >= epochEnd) return (sRates, bRates, 0);
        uint256 remainingTime = epochEnd - block.timestamp;

        uint256 accrued = epochAccrued[epoch];
        uint256 remaining = totalBudget > accrued ? totalBudget - accrued : 0;
        if (remaining == 0) return (sRates, bRates, 0);

        uint16 splitBps = strategy.emissionSplitBps();
        if (splitBps > 10_000) revert InvalidSplit();
        uint256 supplierRemain = (remaining * splitBps) / 10000;

        uint256 agg;
        agg = _sideRates(_supplierAssets, supplierRemain, remainingTime, sRates);
        agg += _sideRates(_borrowerAssets, remaining - supplierRemain, remainingTime, bRates);
        aggRate = SafeCast.toUint128(agg);
    }

    function _sideRates(
        address[] storage assets,
        uint256 sideBudget,
        uint256 remainingTime,
        uint88[] memory rates
    ) internal view returns (uint256 agg) {
        uint256 n = assets.length;
        if (n == 0 || sideBudget == 0) return 0;

        uint256[] memory tvls = new uint256[](n);
        uint256 sideTvl;
        for (uint256 i = 0; i < n; ++i) {
            tvls[i] = _assetTvl(assets[i]);
            sideTvl += tvls[i];
        }

        for (uint256 i = 0; i < n; ++i) {

            uint256 share = sideTvl == 0 ? sideBudget / n : (sideBudget * tvls[i]) / sideTvl;
            uint88 r = SafeCast.toUint88(share / remainingTime);
            rates[i] = r;
            agg += r;
        }
    }

    function _assetTvl(address asset) internal view returns (uint256) {
        AssetMeta memory meta = assetMeta[asset];
        if (meta.underlying == address(0)) return 0;
        uint256 supply = IERC20(asset).totalSupply();
        if (supply == 0) return 0;
        uint256 price = oracle.getAssetPrice(meta.underlying);
        return (supply * price) / (10 ** meta.decimals);
    }

    function _groupTvl(address[] storage assets) internal view returns (uint256 tvl) {
        for (uint256 i = 0; i < assets.length; ++i) {
            tvl += _assetTvl(assets[i]);
        }
    }

    function _cacheMeta(address asset) internal {
        if (assetMeta[asset].underlying != address(0)) return;
        address underlying = IUnderlyingToken(asset).UNDERLYING_ASSET_ADDRESS();
        assetMeta[asset] = AssetMeta({underlying: underlying, decimals: IERC20Decimals(underlying).decimals()});
    }

    function _applyBudgetToRemainingEpoch(uint256 epoch, uint256 totalBudget) internal {
        if (epoch != current()) return;
        _captureAccrual(epoch);
        (uint88[] memory sRates, uint88[] memory bRates, uint128 aggRate) = _weightedRates(epoch, totalBudget);
        _recordRates(epoch, aggRate);
        for (uint256 i = 0; i < _supplierAssets.length; ++i) {
            _setEmissionRate(_supplierAssets[i], sRates[i]);
        }
        for (uint256 i = 0; i < _borrowerAssets.length; ++i) {
            _setEmissionRate(_borrowerAssets[i], bRates[i]);
        }
    }

    function _setEmissionRate(address asset, uint88 rate) internal {
        address[] memory rewards = new address[](1);
        rewards[0] = kskdToken;
        uint88[] memory rates = new uint88[](1);
        rates[0] = rate;
        IRewardsDistributor(rewardsController).setEmissionPerSecond(asset, rewards, rates);
    }

    function _zeroRemovedAssets(address[] calldata supplierAssets_, address[] calldata borrowerAssets_) internal {
        for (uint256 i; i < _supplierAssets.length; ++i) {
            if (!_contains(supplierAssets_, _supplierAssets[i]) && !_contains(borrowerAssets_, _supplierAssets[i])) {
                _setEmissionRate(_supplierAssets[i], 0);
            }
        }
        for (uint256 i; i < _borrowerAssets.length; ++i) {
            if (!_contains(supplierAssets_, _borrowerAssets[i]) && !_contains(borrowerAssets_, _borrowerAssets[i])) {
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

    function _validateAssetSet(address[] calldata supplierAssets_, address[] calldata borrowerAssets_) internal pure {
        for (uint256 i; i < supplierAssets_.length; ++i) {
            if (supplierAssets_[i] == address(0)) revert ZeroAddress();
            for (uint256 j = i + 1; j < supplierAssets_.length; ++j) {
                if (supplierAssets_[i] == supplierAssets_[j]) revert DuplicateAsset(supplierAssets_[i]);
            }
            for (uint256 j; j < borrowerAssets_.length; ++j) {
                if (supplierAssets_[i] == borrowerAssets_[j]) revert DuplicateAsset(supplierAssets_[i]);
            }
        }
        for (uint256 i; i < borrowerAssets_.length; ++i) {
            if (borrowerAssets_[i] == address(0)) revert ZeroAddress();
            for (uint256 j = i + 1; j < borrowerAssets_.length; ++j) {
                if (borrowerAssets_[i] == borrowerAssets_[j]) revert DuplicateAsset(borrowerAssets_[i]);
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

    function _setRewardsController(address rewardsController_) internal {
        if (rewardsController_ == address(0)) revert ZeroAddress();
        address old = rewardsController;
        rewardsController = rewardsController_;
        emit RewardsControllerSet(old, rewardsController_);
    }
}
