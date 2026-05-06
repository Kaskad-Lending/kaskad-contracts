# Kaskad Protocol

Decentralized lending protocol with integrated DAO governance and tokenomics.

## Overview

Kaskad pairs a permissionless lending core with a custom on-chain incentive layer:

- **Lending/Borrowing** — overcollateralized lending with KSKD reward accrual hooks
- **$KSKD Token** — fixed 1B-supply governance and utility token
- **DAO Governance** — epoch-based weighted voting over bounded protocol parameters
- **Emissions & Rewards** — lazy-accrual distribution to suppliers and borrowers, gated by eligibility (min deposit, uptime, LTV)
- **Revenue Splits** — protocol revenue routed between voters, core funding, and the DAO treasury
- **Buyback & Burn** — permissionless KSKD buyback funded by protocol revenue via UniswapV2

## Token Distribution

| Allocation | Percentage |
|------------|-----------:|
| Emission Vault (User Rewards) | 39% |
| Ecosystem Treasury | 25.24% |
| Community Round | 23.26% |
| Team (Vesting) | 12.5% |

### Team Vesting

- **Cliff:** 9 months
- **Linear vesting:** 35 months after cliff
- **TGE unlock:** 0%

## Emissions & Eligibility

Emissions are split 50% to suppliers / 50% to borrowers, subject to per-asset utilization caps. Distribution is epoch-based and proportional to each participant's TVL share. Eligibility thresholds are governance-bounded:

- **Suppliers:** minimum deposit and minimum per-epoch uptime
- **Borrowers:** minimum LTV and minimum per-epoch uptime

Voters set the active values within bounded ranges defined by `DecisionParams`.

## Architecture

### Token & Vesting

| Contract | Description |
|----------|-------------|
| `src/KSKD.sol` | ERC-20 governance token (1B fixed supply, burnable) |
| `src/vesting/TeamVesting.sol` | Team allocation with cliff + linear vesting |
| `src/vesting/CommunityRoundVesting.sol` | Community round vesting with milestone bonuses |

### DAO & Governance

| Contract | Description |
|----------|-------------|
| `src/dao/KaskadGovernor.sol` | Epoch-based weighted voting on bounded parameters |
| `src/dao/KaskadStrategy.sol` | Voting weight and reward eligibility (TVL + staking + loyalty) |
| `src/dao/KaskadActivityTracker.sol` | Per-user activity tracking and epoch reward finalization |
| `src/dao/EmissionManager.sol` | Distribution orchestrator for epoch emissions |
| `src/dao/KSKDEmissionVault.sol` | KSKD reserve backing the emission schedule (39% of supply) |

### Rewards & Pools

| Contract | Description |
|----------|-------------|
| `src/KaskadRewardsController.sol` | Lazy-accrual KSKD reward distribution to suppliers/borrowers |
| `src/pools/StKSKDVault.sol` | Staking vault with time-weighted entry tracking |
| `src/pools/GrowthPool.sol` | Milestone-based incentive distribution against TVL targets |

### Revenue & Buyback

| Contract | Description |
|----------|-------------|
| `src/revenue-splitter/DaoRevenueSplitter.sol` | DAO treasury split (voters / core / treasury) |
| `src/revenue-splitter/BasketRevenueSplitter.sol` | Multi-asset revenue aggregation |
| `src/utils/Basket4626.sol` | Multi-asset ERC-4626-style basket vault for the DAO treasury |
| `src/utils/SupplyAdjustment.sol` | Permissionless buyback-and-burn via UniswapV2 |
| `src/utils/DecisionParams.sol` | Governance parameter bounds and validation |

## Build & Test

```bash
forge install
forge build
forge test
forge test -vvv
```

## License

MIT
