# AUDIT SCOPE — Revision 3

**Status**: Updated for rev3 audit review.

## 1. Project Overview

**Kaskad Protocol** — DeFi lending protocol built on AAVE v3.3 fork with custom tokenomics layer.

This document defines the audit scope for **Kaskad Tokenomics Contracts** — the native KSKD token ecosystem that includes governance, staking, emissions, vesting, and revenue distribution mechanisms.

---

## 2. In Scope: Tokenomics Contracts

**19 contracts — 4,461 LOC (3,308 nSLOC)**

### 2.1 Core Token Contracts

| Contract | Path | LOC | nSLOC | Description |
|----------|------|----:|------:|-------------|
| `KSKD.sol` | `src/KSKD.sol` | 26 | 21 | Native ERC20 token (1B supply, fixed distribution, burn) |
| `StKSKDVault.sol` | `src/pools/StKSKDVault.sol` | 141 | 97 | Staking vault with time-weighted entry tracking |

### 2.2 DAO & Governance Contracts

| Contract | Path | LOC | nSLOC | Description |
|----------|------|----:|------:|-------------|
| `KaskadGovernor.sol` | `src/dao/KaskadGovernor.sol` | 238 | 179 | Epoch-based weighted voting for protocol parameters |
| `KaskadStrategy.sol` | `src/dao/KaskadStrategy.sol` | 645 | 515 | Voting weight calculation (TVL + staking + loyalty) |
| `KaskadActivityTracker.sol` | `src/dao/KaskadActivityTracker.sol` | 683 | 480 | User activity tracking & reward finalization |

### 2.3 Emission & Rewards Contracts

| Contract | Path | LOC | nSLOC | Description |
|----------|------|----:|------:|-------------|
| `KSKDEmissionVault.sol` | `src/dao/KSKDEmissionVault.sol` | 116 | 79 | Epoch-based token emission schedule (39% of supply) |
| `EmissionManager.sol` | `src/dao/EmissionManager.sol` | 142 | 110 | Distribution orchestrator for epoch emissions |
| `KaskadRewardsController.sol` | `src/KaskadRewardsController.sol` | 637 | 507 | Rewards distribution to suppliers/borrowers |

### 2.4 Vesting Contracts

| Contract | Path | LOC | nSLOC | Description |
|----------|------|----:|------:|-------------|
| `TeamVesting.sol` | `src/vesting/TeamVesting.sol` | 217 | 141 | Team tokens 12.5%, 9mo cliff, 35mo linear vesting |
| `CommunityRoundVesting.sol` | `src/vesting/CommunityRoundVesting.sol` | 316 | 211 | Community rounds with milestone bonuses |

### 2.5 Growth & Incentives Contracts

| Contract | Path | LOC | nSLOC | Description |
|----------|------|----:|------:|-------------|
| `GrowthPool.sol` | `src/pools/GrowthPool.sol` | 269 | 185 | Milestone-based incentive distribution (TVL targets) |

### 2.6 Revenue Distribution Contracts

| Contract | Path | LOC | nSLOC | Description |
|----------|------|----:|------:|-------------|
| `DaoRevenueSplitter.sol` | `src/revenue-splitter/DaoRevenueSplitter.sol` | 206 | 164 | DAO treasury splits (voters/core/treasury) |
| `BasketRevenueSplitter.sol` | `src/revenue-splitter/BasketRevenueSplitter.sol` | 109 | 94 | Revenue token aggregation and splitting |
| `SupplyAdjustment.sol` | `src/utils/SupplyAdjustment.sol` | 175 | 119 | Permissionless buyback-and-burn via UniswapV2 |

### 2.7 Utility Contracts

| Contract | Path | LOC | nSLOC | Description |
|----------|------|----:|------:|-------------|
| `Basket4626.sol` | `src/utils/Basket4626.sol` | 251 | 199 | Multi-asset ERC4626-style basket vault |
| `DecisionParams.sol` | `src/utils/DecisionParams.sol` | 130 | 94 | Governance parameter ranges/bounds |

### 2.8 Interfaces

| Contract | Path | LOC | nSLOC | Description |
|----------|------|----:|------:|-------------|
| `IKaskadStrategy.sol` | `src/interfaces/` | 87 | 59 | Strategy interface |
| `IKaskadActivityTracker.sol` | `src/interfaces/` | 43 | 32 | Activity tracker interface |
| `IEmissionManager.sol` | `src/interfaces/` | 30 | 22 | Emission manager interface |

---

## 3. EXPLICITLY OUT OF SCOPE

### 3.1 AAVE v3 Protocol (Submodule)

**WARNING: The AAVE v3 protocol is intentionally embedded as a git submodule and is NOT part of this audit scope.**

The Kaskad lending core is a fork of AAVE v3 Origin, located at: `lib/aave-v3-origin/`

**Rationale**: AAVE v3 has undergone extensive professional audits (see `lib/aave-v3-origin/audits/`). The protocol is used as-is without modifications to core logic. Any integration points are isolated to interface calls.

**AAVE contracts NOT in scope include:**

- Pool, PoolConfigurator
- AToken, VariableDebtToken, StableDebtToken
- DefaultReserveInterestRateStrategy
- All AAVE libraries and periphery contracts

### 3.2 Oracle Security & Price Manipulation

**WARNING: Oracle security and price manipulation attacks are NOT in scope for this audit.**

**Out of scope:**

- Price feed manipulation attacks
- Oracle freshness/staleness issues
- Flash loan-based price manipulation
- Chainlink aggregator security
- Mock oracle implementations (`src/mocks/Aggregator.sol`, `src/mocks/MockPriceOracle.sol`)

**Rationale**: The oracle infrastructure relies on external price feeds (production) or mock oracles (testing). Oracle security is a separate concern requiring specialized review.

### 3.3 Admin Key Management & External Wallet Security

**WARNING: Administrative wallet security and multisig operations are NOT in scope.**

**Out of scope:**

- Multisig wallet security (e.g., Gnosis Safe)
- Private key management procedures
- Admin operational security
- Social engineering attacks on admins
- Hardware wallet security

**Addresses designated as admin/timelock:**

- Governance timelock (execution)
- coreFundingWallet (Kaspa Core donations)
- ecosystemTreasury (ecosystem fund)
- teamVesting admin role

### 3.4 Mock Contracts (Testing Only)

| Contract | Path | Reason |
|----------|------|--------|
| `Aggregator.sol` | `src/mocks/` | Test oracle mock |
| `ERC20Mintable.sol` | `src/mocks/` | Test token mock |
| `IAggregator.sol` | `src/mocks/` | Test interface |
| `MockKSKD.sol` | `src/mocks/` | Mintable test token |
| `MockPriceOracle.sol` | `src/mocks/` | Test oracle |
| `WIKAS.sol` | `src/mocks/` | Wrapped native token mock |

### 3.5 Deployment & Configuration Contracts

| Contract | Path | Reason |
|----------|------|--------|
| `OneTimeDeployer.sol` | `src/deploy/` | One-time deployment helper, not runtime |
| `EpochConfig.sol` | `src/config/kaskad/` | Pure epoch timing calculations |
| `KaskadMarketConfig.sol` | `src/config/kaskad/` | Market configuration data |
| `Errors.sol` | `src/utils/` | Shared error definitions |
| `MarketInput.sol` | `src/` | Market input struct |

### 3.6 External Dependencies (Not Custom Code)

- OpenZeppelin contracts
- UniswapV2 core/periphery
- forge-std library
- solidity-lib

---

## 4. Trust Assumptions

The following trust assumptions apply to the tokenomics contracts:

1. **Timelock Admin**: The governance timelock is assumed to be controlled by a legitimate governance process. Timelock has elevated privileges across the system.

2. **Oracle Integrity**: Price feeds are assumed to be accurate and not manipulated. Oracle-dependent calculations (Basket4626, SupplyAdjustment, Strategy) rely on this assumption.

3. **AAVE Protocol Integrity**: The underlying AAVE v3 protocol is assumed to function correctly per its audited specifications.

4. **UniswapV2 Pair Integrity**: DEX pairs used in SupplyAdjustment are assumed to have sufficient liquidity and not be manipulable (oracle slippage protection exists).

---

## 5. Key Security Concerns (Audit Focus Areas)

1. **Token Distribution Logic** — KSKD initial minting and allocation percentages
2. **Epoch-Based Emissions** — Correct emission schedule and claiming logic
3. **Vesting Schedules** — Cliff and linear vesting calculation accuracy
4. **Voting Weight Calculation** — TVL, staking, and loyalty component math
5. **Governance Finalization** — Epoch voting window and decision application
6. **Reward Eligibility** — Uptime tracking and threshold enforcement
7. **Revenue Splits** — Correct BPS calculations and fund routing
8. **Reentrancy Protection** — All external calls and state changes
9. **Access Control** — Role-based permissions and initialization guards
10. **Integer Overflow/Underflow** — Especially in BPS calculations
11. **Front-Running** — Permissionless trigger functions (GrowthPool, recycleUndistributed)

---

## 6. Contract Dependency Graph

**KSKD Token Distribution:**

- KSKDEmissionVault (holds 39%) → EmissionManager → KaskadRewardsController → KaskadActivityTracker → KaskadStrategy
- StKSKDVault (staking) → KaskadStrategy (voting weight)
- GrowthPool (incentives) → KaskadStrategy (TVL provider) + KaskadRewardsController (TVL rewards) + CommunityRoundVesting (investor rewards)
- TeamVesting (12.5%)
- CommunityRoundVesting (~23.26%)
- EcosystemTreasury (~25.24%)

**Governance:**

- KaskadGovernor → KaskadStrategy (voting weight) + DecisionParams (bounds)

**Revenue Flow:**

- BasketRevenueSplitter → Basket4626 → DaoRevenueSplitter → Voters / Core / Treasury
- SupplyAdjustment → UniswapV2 → KSKD burn

---

## 7. Audit Deliverables Expected

1. Security audit report covering all in-scope contracts
2. Severity classification (Critical / High / Medium / Low / Informational)
3. Proof-of-concept for any vulnerabilities found
4. Recommendations for fixes
5. Re-audit of fixes (if applicable)

---

## 8. Version Information

- **Solidity Version**: ^0.8.24
- **Compiler Settings**: See `foundry.toml`
- **Repository**: `Kaskad-Lending/kaskad-squashed` branch `rev3`
- **Commit Hash**: `0ac10082af7ffcd6d66893f76a6397204f41a821`
- **Total In-Scope LOC**: 4,461 (3,308 nSLOC)

---

## 9. Contact

For questions regarding audit scope, contact the Kaskad team.

---

*Document Version: 3.0*
*Last Updated: February 2026*
