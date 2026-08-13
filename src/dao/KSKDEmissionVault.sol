// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";

contract KSKDEmissionVault is Initializable, Ownable2Step, EpochConfig {
    using SafeERC20 for IERC20;

    IERC20 public kskd;
    address public emissionManager;
    uint256 public tgeTimestamp;
    uint256 public emissionPool;

    uint256 public emittedTotal;
    mapping(uint256 => bool) public epochClaimed;

    error ZeroAddress();
    error EpochAlreadyClaimed();
    error ExceedsEmissionPool();
    error InvalidEpoch();
    error NotInitialized();
    error UnauthorizedCaller();

    event EmissionPulled(uint256 indexed epoch, address indexed to, uint256 amount);
    event Initialized(address indexed kskd, uint256 emissionPool, uint256 tgeTimestamp);
    event EmissionManagerSet(address indexed oldEmissionManager, address indexed newEmissionManager);
    event EmergencyWithdraw(address indexed token, address indexed to, uint256 amount);

    modifier onlyEmissionManager() {
        if (msg.sender != emissionManager) revert UnauthorizedCaller();
        _;
    }

    constructor(uint256 epochStartTimestamp, uint256 epochDuration)
        Ownable(msg.sender)
        EpochConfig(epochStartTimestamp, epochDuration)
    {}

    function initialize(IERC20 kskd_, address emissionManager_) external initializer {
        if (address(kskd_) == address(0)) revert ZeroAddress();
        if (emissionManager_ == address(0)) revert ZeroAddress();

        kskd = kskd_;
        tgeTimestamp = block.timestamp;
        emissionPool = kskd_.balanceOf(address(this));

        _setEmissionManager(emissionManager_);

        emit Initialized(address(kskd_), emissionPool, tgeTimestamp);
    }

    function setEmissionManager(address emissionManager_) external onlyOwner {
        _setEmissionManager(emissionManager_);
    }

    function emergencyWithdraw(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        token.safeTransfer(to, amount);
        emit EmergencyWithdraw(address(token), to, amount);
    }

    function epochEmission(uint256 epoch) public view returns (uint256) {
        if (epoch < 6) {
            return emissionPool / 117;
        } else if (epoch < 12) {
            return (emissionPool * 2) / 117;
        } else if (epoch < 18) {
            return emissionPool / 39;
        } else if (epoch < 35) {
            return (emissionPool * 9) / 221;
        }

        return 0;
    }

    function pullForEpoch(uint256 epoch, address to) external onlyEmissionManager returns (uint256 amount) {
        if (address(kskd) == address(0)) revert NotInitialized();
        if (to == address(0)) revert ZeroAddress();

        uint256 currentEpoch = current();
        if (epoch > currentEpoch) {
            revert InvalidEpoch();
        }

        if (epochClaimed[epoch]) revert EpochAlreadyClaimed();

        amount = epochEmission(epoch);
        if (amount == 0) revert InvalidEpoch();

        uint256 newTotal = emittedTotal + amount;
        if (newTotal > emissionPool) revert ExceedsEmissionPool();

        epochClaimed[epoch] = true;
        emittedTotal = newTotal;

        kskd.safeTransfer(to, amount);
        emit EmissionPulled(epoch, to, amount);
    }

    function remainingEmissions() external view returns (uint256) {
        return emissionPool - emittedTotal;
    }

    function _setEmissionManager(address emissionManager_) internal {
        if (emissionManager_ == address(0)) revert ZeroAddress();

        address oldEmissionManager = emissionManager;
        emissionManager = emissionManager_;

        emit EmissionManagerSet(oldEmissionManager, emissionManager_);
    }
}
