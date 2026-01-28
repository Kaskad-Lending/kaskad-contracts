// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {EpochConfig} from "../config/kaskad/EpochConfig.sol";

/// @title KSKDEmissionVault
/// @notice Holds KSKD tokens for epoch-based emission distribution
/// @dev Deploy BEFORE KSKD token, then KSKD mints to this address, then call initialize()
contract KSKDEmissionVault is Initializable, AccessControl, EpochConfig {
    using SafeERC20 for IERC20;

    bytes32 public constant EMISSION_MANAGER_ROLE = keccak256("EMISSION_MANAGER_ROLE");

    IERC20 public kskd;
    uint256 public tgeTimestamp;
    uint256 public emissionPool;

    uint256 public emittedTotal;
    mapping(uint256 => bool) public epochClaimed;

    error ZeroAddress();
    error EpochAlreadyClaimed();
    error ExceedsEmissionPool();
    error InvalidEpoch();
    error NotInitialized();

    event EmissionPulled(uint256 indexed epoch, address indexed to, uint256 amount);
    event Initialized(address indexed kskd, uint256 emissionPool, uint256 tgeTimestamp);

    constructor() {}

    /// @notice Initialize vault after KSKD tokens are minted to this address (one-time)
    /// @param kskd_ The KSKD token address
    /// @param emissionManager Address that can pull emissions
    function initialize(
        IERC20 kskd_,
        address emissionManager
    ) external initializer {
        if (address(kskd_) == address(0)) revert ZeroAddress();
        if (emissionManager == address(0)) revert ZeroAddress();

        kskd = kskd_;
        tgeTimestamp = block.timestamp;
        emissionPool = kskd_.balanceOf(address(this));

        _grantRole(EMISSION_MANAGER_ROLE, emissionManager);

        emit Initialized(address(kskd_), emissionPool, tgeTimestamp);
    }

    function epochEmission(uint256 epoch) public view returns (uint256) {
        uint256 monthsSinceTge = epoch;

        if (monthsSinceTge < 6) {
            return (emissionPool * 33) / 10000; // 0.33%
        } else if (monthsSinceTge < 12) {
            return (emissionPool * 66) / 10000; // 0.66%
        } else if (monthsSinceTge < 18) {
            return (emissionPool * 100) / 10000; // 1%
        } else if (monthsSinceTge < 35) {
            return (emissionPool * 159) / 10000; // 1.59%
        }

        return 0;
    }

    function pullForEpoch(
        uint256 epoch,
        address to
    ) external onlyRole(EMISSION_MANAGER_ROLE) returns (uint256 amount) {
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
}
