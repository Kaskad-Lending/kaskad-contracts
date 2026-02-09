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

    bytes32 public constant EMISSION_MANAGER_ROLE =
        keccak256("EMISSION_MANAGER_ROLE");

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

    event EmissionPulled(
        uint256 indexed epoch,
        address indexed to,
        uint256 amount
    );
    event Initialized(
        address indexed kskd,
        uint256 emissionPool,
        uint256 tgeTimestamp
    );

    constructor(uint256 epochStartTimestamp) EpochConfig(epochStartTimestamp) {}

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

    /// @notice Calculate emission for a given epoch
    /// @dev Whitepaper rates are % of totalSupply, but emissionPool = 39% of totalSupply.
    ///      We use exact fractions of emissionPool so 100% is distributed over 35 epochs:
    ///        Phase 1 (0-5):   2% of supply / 6  = pool/117  (~0.855% of pool/epoch)
    ///        Phase 2 (6-11):  4% of supply / 6  = pool*2/117 (~1.709% of pool/epoch)
    ///        Phase 3 (12-17): 6% of supply / 6  = pool/39    (~2.564% of pool/epoch)
    ///        Phase 4 (18-34): 27% of supply / 17 = pool*9/221 (~4.072% of pool/epoch)
    ///      Total: 6/117 + 12/117 + 6/39 + 153/221 = 12/39 + 27/39 = 39/39 = 100%
    function epochEmission(uint256 epoch) public view returns (uint256) {
        if (epoch < 6) {
            return emissionPool / 117; // Phase 1: ~0.855% of pool
        } else if (epoch < 12) {
            return (emissionPool * 2) / 117; // Phase 2: ~1.709% of pool
        } else if (epoch < 18) {
            return emissionPool / 39; // Phase 3: ~2.564% of pool
        } else if (epoch < 35) {
            return (emissionPool * 9) / 221; // Phase 4: ~4.072% of pool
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
