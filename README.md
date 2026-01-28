# Kaskad Protocol

Decentralized lending protocol built on [Aave V3.3](https://github.com/aave/aave-v3-origin) with integrated DAO governance and tokenomics.

## Protocol Overview

Kaskad is a lending protocol with:
- **Lending/Borrowing** - Aave V3.3 core with custom extensions
- **$KSKD Token** - Governance and utility token (1B supply)
- **DAO Governance** - Epoch-based voting with parameter control
- **Reward System** - Lazy calculation reward distribution for suppliers/borrowers

## Token Distribution

| Allocation | Percentage |
|------------|------------|
| Emission Vault (User Rewards) | 39% |
| Ecosystem Treasury | 25.24% |
| Community Round | 23.26% |
| Team (Vesting) | 12.5% |

### Team Vesting
- **Cliff:** 9 months
- **Linear Vesting:** 35 months after cliff
- **TGE:** 0%

## Core Contracts

### Token & Vesting
- `src/KSKD.sol` - Main governance token
- `src/vesting/TeamVesting.sol` - Team token vesting
- `src/vesting/CommunityRoundVesting.sol` - Community round vesting

### DAO & Governance
- `src/dao/KaskadGovernor.sol` - Epoch-based governance
- `src/dao/KaskadStrategy.sol` - Voting weight & eligibility
- `src/dao/KaskadActivityTracker.sol` - User activity tracking
- `src/dao/EmissionManager.sol` - KSKD emission distribution
- `src/dao/KSKDEmissionVault.sol` - Emission token storage

### Rewards
- `src/KaskadRewardsController.sol` - Extended Aave rewards with lazy calculation
- `src/pools/StKSKDVault.sol` - Staked KSKD vault
- `src/pools/GrowthPool.sol` - Growth incentive pool

### Revenue & Buyback
- `src/revenue-splitter/DaoRevenueSplitter.sol` - Protocol revenue distribution
- `src/utils/SupplyAdjustment.sol` - Buyback & burn mechanism
- `src/utils/Basket4626.sol` - Multi-token vault for DAO treasury

## Dependencies

- [Aave V3.3](https://github.com/aave-dao/aave-v3-origin) - Core lending protocol
- [Uniswap V2](https://github.com/Uniswap/v2-core) - DEX for buyback
- [OpenZeppelin](https://github.com/OpenZeppelin/openzeppelin-contracts) - Security primitives
- [Forge Std](https://github.com/foundry-rs/forge-std) - Testing framework

## Build & Test

```bash
# Install dependencies
forge install

# Build
forge build

# Run tests
forge test

# Run tests with verbosity
forge test -vvv
```

## Audit Scope

Primary contracts for audit:
1. Token contracts (`src/KSKD.sol`, `src/vesting/*.sol`)
2. DAO contracts (`src/dao/*.sol`)
3. Rewards controller (`src/KaskadRewardsController.sol`)
4. Revenue system (`src/revenue-splitter/*.sol`, `src/utils/SupplyAdjustment.sol`)
5. Pools (`src/pools/*.sol`)

Note: Aave V3 core contracts in `lib/aave-v3-origin` are out of scope (already audited).

## License

MIT
