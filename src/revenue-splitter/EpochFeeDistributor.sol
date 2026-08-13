// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IPool} from "@aave-v3-origin/src/contracts/interfaces/IPool.sol";

interface IKaskadGovernorView {
    function epochFinalized(uint256 epoch) external view returns (bool);
    function epochDecision(uint256 epoch, uint8 decision) external view returns (uint16);
    function hasVoted(uint256 epoch, address voter, uint8 decision) external view returns (bool);
}

interface IActivityTrackerView {
    function getUserTwabForEpoch(address user, address asset, uint256 epochId) external view returns (uint256);
    function getTotalSupplyTwabForEpoch(address asset, uint256 epochId) external view returns (uint256);
    function epochIndexSnapshot(address asset, address reward, uint256 epochId) external view returns (uint256);
}

interface ICollector {
    function transfer(IERC20 token, address recipient, uint256 amount) external;
}

interface IRewardsControllerLike {
    function getAssetsList() external view returns (address[] memory);

    function syncEpochs(uint256 maxEpochs) external returns (uint256);
}

contract EpochFeeDistributor is Ownable2Step, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error EpochOutOfOrder(uint256 expected);
    error EpochNotFinalized(uint256 epoch);
    error EpochNotSettled(uint256 epoch);
    error EpochClosed(uint256 epoch);
    error NoUnits(uint256 epoch);
    error NotVoter(uint256 epoch);
    error NothingClaimable();
    error SweepNotReady(uint256 epoch, uint256 readyAt);
    error ClaimsStarted(uint256 epoch);
    error ReservedBalance(address token);

    event WiringSet(bytes32 indexed slot, address indexed oldAddr, address indexed newAddr);
    event SweepDelaySet(uint64 delay);
    event EpochSettled(uint256 indexed epoch, uint256 totalUnits, address[] feeTokens);
    event TokenSplit(
        uint256 indexed epoch,
        address indexed token,
        uint256 toOperational,
        uint256 toVoters,
        uint256 toBuyback,
        uint256 toCore,
        uint256 toReserve
    );
    event FeesClaimed(address indexed user, uint256 indexed epoch, uint256 units);
    event FeeTransferred(address indexed user, uint256 indexed epoch, address indexed token, uint256 amount);
    event EpochSwept(uint256 indexed epoch);
    event EpochCancelled(uint256 indexed epoch);

    struct EpochInfo {
        uint64 settledAt;
        bool swept;
        bool cancelled;
        bool anyClaim;
    }

    struct Config {
        IPool pool;
        ICollector collector;
        address kskd;
        IKaskadGovernorView governor;
        IActivityTrackerView tracker;
        IRewardsControllerLike rewardsController;
        address operationalTreasury;
        address supplyAdjustment;
        address coreWallet;
        address daoReserve;
        address owner;
    }

    uint16 public constant DAO_SHARE_BPS = 6500;
    uint16 internal constant BPS = 10_000;
    uint8 internal constant NUM_DECISIONS = 10;
    uint8 internal constant D7_VOTERS = 7;
    uint8 internal constant D8_BURN = 8;
    uint8 internal constant D9_CORE = 9;

    IPool public immutable pool;
    ICollector public immutable collector;
    address public immutable kskd;

    IKaskadGovernorView public governor;
    IActivityTrackerView public tracker;
    IRewardsControllerLike public rewardsController;
    address public operationalTreasury;
    address public supplyAdjustment;
    address public coreWallet;
    address public daoReserve;
    uint64 public sweepDelay = 180 days;

    uint256 public nextEpochToSettle;
    mapping(uint256 => EpochInfo) public epochInfo;
    mapping(uint256 => address[]) internal _feeTokens;
    mapping(uint256 => address[]) internal _unitsAssets;
    mapping(uint256 => uint256) public totalUnits;
    mapping(uint256 => mapping(address => uint256)) public feePool;
    mapping(uint256 => mapping(address => uint256)) public claimedFromPool;
    mapping(uint256 => mapping(address => bool)) public claimed;

    mapping(address => uint256) public reservedBalance;

    constructor(Config memory c) Ownable(c.owner) {
        if (
            address(c.pool) == address(0) || address(c.collector) == address(0) || c.kskd == address(0)
                || address(c.governor) == address(0) || address(c.tracker) == address(0)
                || address(c.rewardsController) == address(0) || c.operationalTreasury == address(0)
                || c.supplyAdjustment == address(0) || c.coreWallet == address(0) || c.daoReserve == address(0)
        ) revert ZeroAddress();
        pool = c.pool;
        collector = c.collector;
        kskd = c.kskd;
        governor = c.governor;
        tracker = c.tracker;
        rewardsController = c.rewardsController;
        operationalTreasury = c.operationalTreasury;
        supplyAdjustment = c.supplyAdjustment;
        coreWallet = c.coreWallet;
        daoReserve = c.daoReserve;
    }

    function setGovernor(address a) external onlyOwner {
        _wire(a, address(governor), "governor");
        governor = IKaskadGovernorView(a);
    }

    function setTracker(address a) external onlyOwner {
        _wire(a, address(tracker), "tracker");
        tracker = IActivityTrackerView(a);
    }

    function setRewardsController(address a) external onlyOwner {
        _wire(a, address(rewardsController), "rewardsController");
        rewardsController = IRewardsControllerLike(a);
    }

    function setOperationalTreasury(address a) external onlyOwner {
        _wire(a, operationalTreasury, "operationalTreasury");
        operationalTreasury = a;
    }

    function setSupplyAdjustment(address a) external onlyOwner {
        _wire(a, supplyAdjustment, "supplyAdjustment");
        supplyAdjustment = a;
    }

    function setCoreWallet(address a) external onlyOwner {
        _wire(a, coreWallet, "coreWallet");
        coreWallet = a;
    }

    function setDaoReserve(address a) external onlyOwner {
        _wire(a, daoReserve, "daoReserve");
        daoReserve = a;
    }

    function setSweepDelay(uint64 delay) external onlyOwner {
        sweepDelay = delay;
        emit SweepDelaySet(delay);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    function _wire(address newAddr, address oldAddr, bytes32 slot) internal {
        if (newAddr == address(0)) revert ZeroAddress();
        emit WiringSet(slot, oldAddr, newAddr);
    }

    function settleEpoch(uint256 epoch) external nonReentrant whenNotPaused {
        if (epoch != nextEpochToSettle) revert EpochOutOfOrder(nextEpochToSettle);
        if (!governor.epochFinalized(epoch)) revert EpochNotFinalized(epoch);

        rewardsController.syncEpochs(0);
        address[] memory rewarded = rewardsController.getAssetsList();
        uint256 total;
        for (uint256 i = 0; i < rewarded.length; ++i) {
            total += _assetUnits(rewarded[i], epoch, address(0));
        }
        if (total == 0) {
            epochInfo[epoch].settledAt = uint64(block.timestamp);
            nextEpochToSettle = epoch + 1;
            emit EpochSettled(epoch, 0, _feeTokens[epoch]);
            return;
        }
        totalUnits[epoch] = total;
        _unitsAssets[epoch] = rewarded;

        address[] memory underlyings = pool.getReservesList();
        pool.mintToTreasury(underlyings);
        for (uint256 i = 0; i < underlyings.length; ++i) {
            address u = underlyings[i];
            address aToken = pool.getReserveData(u).aTokenAddress;

            uint256 colBal = IERC20(aToken).balanceOf(address(collector));
            if (colBal > 0) {
                collector.transfer(IERC20(aToken), address(this), colBal);
            }
            uint256 aBal = IERC20(aToken).balanceOf(address(this));
            if (aBal > 0) {
                uint256 avail = IERC20(u).balanceOf(aToken);
                uint256 amt = aBal < avail ? aBal : avail;
                if (amt > 0) pool.withdraw(u, amt, address(this));
            }

            uint256 newFees = IERC20(u).balanceOf(address(this)) - reservedBalance[u];
            if (newFees > 0) {
                _split(epoch, u, newFees);
            }
        }

        epochInfo[epoch].settledAt = uint64(block.timestamp);
        nextEpochToSettle = epoch + 1;
        emit EpochSettled(epoch, total, _feeTokens[epoch]);
    }

    struct SplitAmounts {
        uint256 operational;
        uint256 voters;
        uint256 buyback;
        uint256 core;
        uint256 reserve;
    }

    function _computeSplit(uint256 epoch, uint256 amount) internal view returns (SplitAmounts memory s) {
        uint256 dao = (amount * DAO_SHARE_BPS) / BPS;
        s.operational = amount - dao;

        uint256 d7 = governor.epochDecision(epoch, D7_VOTERS);
        uint256 d8 = governor.epochDecision(epoch, D8_BURN);
        uint256 d9 = governor.epochDecision(epoch, D9_CORE);
        uint256 divisor = d7 + d8 + d9;
        if (divisor < BPS) divisor = BPS;

        s.voters = (dao * d7) / divisor;
        s.buyback = (dao * d8) / divisor;
        s.core = (dao * d9) / divisor;
        s.reserve = dao - s.voters - s.buyback - s.core;
    }

    function _split(uint256 epoch, address token, uint256 amount) internal {
        SplitAmounts memory s = _computeSplit(epoch, amount);

        IERC20 t = IERC20(token);
        if (s.operational > 0) t.safeTransfer(operationalTreasury, s.operational);
        if (s.buyback > 0) t.safeTransfer(supplyAdjustment, s.buyback);
        if (s.core > 0) t.safeTransfer(coreWallet, s.core);
        if (s.reserve > 0) t.safeTransfer(daoReserve, s.reserve);

        if (s.voters > 0) {
            feePool[epoch][token] = s.voters;
            reservedBalance[token] += s.voters;
            _feeTokens[epoch].push(token);
        }
        emit TokenSplit(epoch, token, s.operational, s.voters, s.buyback, s.core, s.reserve);
    }

    function claimFees(uint256[] calldata epochs) external nonReentrant whenNotPaused {
        bool claimedAny;
        for (uint256 i = 0; i < epochs.length; ++i) {
            uint256 epoch = epochs[i];
            EpochInfo storage info = epochInfo[epoch];
            if (info.settledAt == 0) revert EpochNotSettled(epoch);
            if (info.swept || info.cancelled || claimed[epoch][msg.sender]) continue;
            if (!hasVotedAny(epoch, msg.sender)) revert NotVoter(epoch);

            uint256 units = userUnits(msg.sender, epoch);
            if (units == 0) revert NoUnits(epoch);

            claimed[epoch][msg.sender] = true;
            info.anyClaim = true;
            claimedAny = true;

            uint256 total = totalUnits[epoch];
            address[] storage tokens = _feeTokens[epoch];
            for (uint256 j = 0; j < tokens.length; ++j) {
                address token = tokens[j];
                uint256 amt = (feePool[epoch][token] * units) / total;
                if (amt == 0) continue;
                claimedFromPool[epoch][token] += amt;
                reservedBalance[token] -= amt;
                IERC20(token).safeTransfer(msg.sender, amt);
                emit FeeTransferred(msg.sender, epoch, token, amt);
            }
            emit FeesClaimed(msg.sender, epoch, units);
        }
        if (!claimedAny) revert NothingClaimable();
    }

    function sweep(uint256 epoch) external onlyOwner {
        EpochInfo storage info = epochInfo[epoch];
        if (info.settledAt == 0) revert EpochNotSettled(epoch);
        if (info.swept || info.cancelled) revert EpochClosed(epoch);
        uint256 readyAt = uint256(info.settledAt) + sweepDelay;
        if (block.timestamp < readyAt) revert SweepNotReady(epoch, readyAt);
        info.swept = true;
        _releasePools(epoch);
        emit EpochSwept(epoch);
    }

    function cancelEpoch(uint256 epoch) external onlyOwner {
        EpochInfo storage info = epochInfo[epoch];
        if (info.settledAt == 0) revert EpochNotSettled(epoch);
        if (info.swept || info.cancelled) revert EpochClosed(epoch);
        if (info.anyClaim) revert ClaimsStarted(epoch);
        info.cancelled = true;
        _releasePools(epoch);
        emit EpochCancelled(epoch);
    }

    function _releasePools(uint256 epoch) internal {
        address[] storage tokens = _feeTokens[epoch];
        for (uint256 i = 0; i < tokens.length; ++i) {
            address token = tokens[i];
            uint256 remainder = feePool[epoch][token] - claimedFromPool[epoch][token];
            if (remainder > 0) {
                reservedBalance[token] -= remainder;
                claimedFromPool[epoch][token] = feePool[epoch][token];
                IERC20(token).safeTransfer(daoReserve, remainder);
            }
        }
    }

    function rescueToken(address token, uint256 amount) external onlyOwner {
        uint256 free = IERC20(token).balanceOf(address(this)) - reservedBalance[token];
        if (amount > free) revert ReservedBalance(token);
        IERC20(token).safeTransfer(daoReserve, amount);
    }

    function hasVotedAny(uint256 epoch, address user) public view returns (bool) {
        for (uint8 d = 1; d <= NUM_DECISIONS; ++d) {
            if (governor.hasVoted(epoch, user, d)) return true;
        }
        return false;
    }

    function userUnits(address user, uint256 epoch) public view returns (uint256 units) {
        address[] storage assets = _unitsAssets[epoch];
        for (uint256 i = 0; i < assets.length; ++i) {
            units += _assetUnits(assets[i], epoch, user);
        }
    }

    function _assetUnits(address asset, uint256 epoch, address user) internal view returns (uint256) {
        uint256 snap = tracker.epochIndexSnapshot(asset, kskd, epoch);
        if (snap == 0) return 0;
        uint256 prev = epoch == 0 ? 0 : tracker.epochIndexSnapshot(asset, kskd, epoch - 1);
        uint256 deltaIndex = snap - prev;
        if (deltaIndex == 0) return 0;
        uint256 twab = user == address(0)
            ? tracker.getTotalSupplyTwabForEpoch(asset, epoch)
            : tracker.getUserTwabForEpoch(user, asset, epoch);
        if (twab == 0) return 0;
        return (twab * deltaIndex) / (10 ** IERC20Metadata(asset).decimals());
    }

    function claimableFor(address user, uint256 epoch)
        external
        view
        returns (address[] memory tokens, uint256[] memory amounts)
    {
        tokens = _feeTokens[epoch];
        amounts = new uint256[](tokens.length);
        EpochInfo storage info = epochInfo[epoch];
        if (info.settledAt == 0 || info.swept || info.cancelled) return (tokens, amounts);
        if (claimed[epoch][user] || !hasVotedAny(epoch, user)) return (tokens, amounts);
        uint256 units = userUnits(user, epoch);
        uint256 total = totalUnits[epoch];
        if (units == 0 || total == 0) return (tokens, amounts);
        for (uint256 i = 0; i < tokens.length; ++i) {
            amounts[i] = (feePool[epoch][tokens[i]] * units) / total;
        }
    }

    function feeTokens(uint256 epoch) external view returns (address[] memory) {
        return _feeTokens[epoch];
    }

    function unitsAssets(uint256 epoch) external view returns (address[] memory) {
        return _unitsAssets[epoch];
    }
}
