# Kaskad Protocol

Kaskad is a decentralized overcollateralized lending protocol with integrated on-chain governance, rewards, fee distribution, staking, and tokenomics.

## Repository Scope

This repository is a focused public representation of Kaskad's protocol contracts. It contains the protocol-owned on-chain logic intended for public review and intentionally excludes most monorepo-only infrastructure, frontend code, deployment history, chain configuration, local development helpers, mocks, migration and rescue tooling, and read-only UI helpers.

The lending core is included as a pinned third-party dependency. The Kaskad working monorepo may contain additional operational contracts that are outside the scope of this repository. For contracts present in both repositories, this repository is intended to preserve the same executable protocol logic.

This repository is a source representation, not a deployment registry. Contract addresses and environment-specific configuration are maintained separately.

## Protocol Overview

- **Lending and borrowing** use a pool and reserve architecture.
- **KSKD rewards** accrue to eligible suppliers and borrowers through the protocol's incentive hooks.
- **DAO governance** operates in epochs and applies bounded protocol decisions.
- **Reward eligibility** uses supplied value, borrowed value, uptime, LTV, staking history, voting locks, and time-weighted balances.
- **Protocol fees** are split between operations, voters, KSKD supply adjustment, core funding, and the DAO reserve.
- **Risk operations** can be restricted to approved contract selectors and authorized by a threshold of registered P-256 credentials.

## Contracts

### Token, Governance, and Eligibility

| Contract | Purpose |
|---|---|
| `src/KSKD.sol` | Fixed-supply ERC-20 token with EIP-2612 permit and holder-initiated burning. |
| `src/dao/KaskadGovernor.sol` | Epoch-based voting over bounded protocol parameters. |
| `src/dao/KaskadStrategy.sol` | Voting weight, supplier and borrower eligibility, position snapshots, and TWAB accounting. |
| `src/dao/KaskadActivityTracker.sol` | User activity tracking, epoch finalization, eligibility checks, and reward accounting. |
| `src/pools/StKSKDVault.sol` | One-to-one KSKD staking vault with historical balance checkpoints and voting locks. |
| `src/utils/DecisionParams.sol` | Shared governance decision identifiers and allowed ranges. |

### Emissions and Rewards

| Contract | Purpose |
|---|---|
| `src/KaskadRewardsController.sol` | Pool-compatible rewards controller with claims, epoch synchronization, reward activation, and undistributed reward rollover. |
| `src/dao/EmissionManager.sol` | Epoch emission configuration with supplier and borrower allocation and rollover accounting. |
| `src/dao/EmissionManagerV2.sol` | TVL-weighted per-asset emission configuration with refreshable weights and epoch budget overrides. |
| `src/dao/KSKDEmissionVault.sol` | Epoch-based KSKD emission schedule and controlled reward funding. |
| `src/config/kaskad/EpochConfig.sol` | Shared immutable epoch timing configuration. |

### Fees, Treasury, and Supply Adjustment

| Contract | Purpose |
|---|---|
| `src/revenue-splitter/EpochFeeDistributor.sol` | Settles protocol fees by epoch and distributes voter, operational, supply adjustment, core, and DAO reserve shares. |
| `src/utils/SupplyAdjustment.sol` | Oracle-priced KSKD buyback and burn in exchange for assets held by the contract. |
| `src/utils/SupplyAdjustmentV2.sol` | Owner-operated KSKD buyback and burn with a separate guardian rescue path. |
| `src/utils/Basket4626.sol` | Oracle-valued multi-asset basket with proportional deposits and redemptions. |

### Access and Vesting

| Contract | Purpose |
|---|---|
| `src/access/KaskadRiskSteward.sol` | Selector-restricted risk actions authorized by a threshold of WebAuthn credentials registered to Safe owners. |
| `src/access/P256Verifier.sol` | P-256 signature verification adapter using OpenZeppelin cryptography. |
| `src/vesting/CommunityRoundVesting.sol` | Community round vesting with a 10% TGE unlock, 180-day cliff, and 540-day linear vesting period. |

Supporting interfaces are located in `src/interfaces`.

## Deployment Script

`script/DeployKaskadTokenomics.s.sol` validates an existing market and tokenomics stack before deploying and wiring the current emission manager, rewards controller, fee distributor, and supply adjustment contracts.

## Build and Test

```bash
git submodule update --init --recursive
forge build
forge test
```

## License

MIT
