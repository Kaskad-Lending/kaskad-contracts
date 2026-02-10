# AUDIT PLAN — Kaskad Tokenomics

## 0. Intent (Keter)

**Why this audit matters:** Kaskad's tokenomics layer manages ~1B KSKD tokens across governance, staking, emissions, vesting, and revenue distribution. A single flaw in reward calculation, vesting math, or access control can result in permanent loss of funds or protocol capture. This audit must find those flaws before mainnet.

**Strategic goal:** Systematically verify that every token flow, every BPS calculation, every epoch boundary, and every permissionless entry point behaves correctly under adversarial conditions.

---

## 1. Architecture Summary (from exploration)

### 1.1 Dependency Graph
```
KSKD Token (1B supply, fixed at deploy)
  ├── KSKDEmissionVault (39%) → EmissionManager → KaskadRewardsController
  │   └── KaskadActivityTracker ←→ KaskadStrategy
  ├── CommunityRoundVesting (23.26%) ← GrowthPool milestone rewards
  ├── TeamVesting (12.5%)
  ├── EcosystemTreasury (25.24%)
  └── StKSKDVault (user staking) → KaskadStrategy (voting weight)

KaskadGovernor → KaskadStrategy (weights) + DecisionParams (bounds)
  └── finalizeEpoch → EmissionManager → KSKDEmissionVault

BasketRevenueSplitter → Basket4626 → DaoRevenueSplitter → Voters/Core/Treasury
SupplyAdjustment → KSKD burn (buyback via oracle pricing)
```

### 1.2 Key Patterns Observed
- **Epoch-based**: 30-day epochs, 7-day voting windows
- **Lazy reward finalization**: rewards computed on-demand per user per epoch
- **Permissionless triggers**: GrowthPool, finalizeEpoch, recycleUndistributed, split
- **Flash loan protection**: 1h voting cooldown, TWAP oracle (7-day, 8 checkpoints)
- **SafeERC20** throughout, **ReentrancyGuard** on critical paths
- **AccessControl** (OZ) for privileged operations

### 1.3 Test Coverage Assessment
- **190 tests** across 20 files. No fuzz tests. No invariant tests.
- Well covered: SupplyAdjustment (17), DaoRevenueSplitter (13), StKSKDVault (11)
- Lightly covered: KSKD (2), EmissionManager (4), BasketRevenueSplitter (3)
- Missing: DecisionParams unit tests, fuzz on BPS math, cross-contract invariants

---

## 2. Audit Phases

### Phase 1 — Critical Financial Core (highest impact, highest complexity)

**Contracts**: KaskadRewardsController, KaskadActivityTracker, KaskadStrategy
**nSLOC**: 1,502 (45% of total scope)

**Why first**: These three form the reward pipeline. Every user's token earnings flow through them. A math error here affects all participants. They have the deepest cross-contract coupling.

**Audit checklist**:
- [ ] **P1.1** KaskadRewardsController — reward accrual math (index-based)
  - Verify index delta × user balance / asset unit = correct reward
  - Check rounding direction (should favor protocol)
  - Verify undistributed tracking & recycling (burn vs rollover BPS)
  - Check `_maybeDistributePreviousEpoch()` idempotency
  - Verify claim functions cannot double-claim
  - Check `configureAssets()` emission-per-second division (÷ DURATION ÷ assets.length)
  - Assess pausable + nonReentrant coverage on all state-mutating functions

- [ ] **P1.2** KaskadActivityTracker — epoch eligibility & TWAP
  - Verify lazy epoch finalization logic (user index vs global index)
  - Check uptime BPS calculation: `(eligibleTime × 10000) / DURATION ≥ threshold`
  - Verify TWAP oracle: ring buffer (8 slots, 1-day interval), staleness (1h), accumulator math
  - Check `closeUserEpochs()` permissionless — can anyone grief a user?
  - Verify epoch boundary transitions don't skip or double-count
  - Check `handleAction()` → only callable by RewardsController

- [ ] **P1.3** KaskadStrategy — voting weight & eligibility
  - Verify TVL component: `(userCollateral / protocolCollateral) × uptime / 10000`
  - Verify loyalty component: `stakeShares × timeBoost + phi × lifetimeVotes`
  - Check timeBoost saturation: `(duration × MAX_BOOST) / (duration + HALF_LIFE)`
  - Verify `cachedTVL` flash loan protection mechanism
  - Check 1h voting cooldown enforcement
  - Verify all parameter application from governor decisions
  - Check `syncParticipation` / `resetEligibility` — ActivityTracker-only access

### Phase 2 — Governance & Emissions

**Contracts**: KaskadGovernor, EmissionManager, KSKDEmissionVault, DecisionParams
**nSLOC**: 462

**Why second**: Governance controls all protocol parameters. Emission schedule is immutable. Errors here are permanent.

**Audit checklist**:
- [ ] **P2.1** KaskadGovernor — voting & finalization
  - No quorum requirement — verify weighted average still produces sane values with 1 voter
  - Verify voting window: opens at epoch end, closes 7 days later
  - Check double-vote prevention per (epoch, decision, user)
  - Verify `finalizeEpoch()` permissionless — race conditions? front-running?
  - Check decision bounds enforcement (min/max from DecisionParams)
  - Verify epoch hook (EmissionManager) failure doesn't block finalization (try/catch)

- [ ] **P2.2** KSKDEmissionVault — emission schedule
  - Verify phase arithmetic sums to 100% of pool over 35 epochs
  - Check rounding: `pool/117`, `pool*2/117`, `pool/39`, `pool*9/221`
  - Verify `emittedTotal + amount ≤ emissionPool` guard
  - Check `epochClaimed` prevents double-pull
  - Verify epoch 35+ returns 0

- [ ] **P2.3** EmissionManager — distribution orchestration
  - Verify `emissionPerSecond = epochEmission / DURATION / assets.length` (division by zero?)
  - Check `emissionSplitBps` not validated ≤ 10000
  - Verify DISTRIBUTOR_ROLE setup path
  - Check idempotency of `maybeDistributeEpoch()`

- [ ] **P2.4** DecisionParams — bounds validation
  - Verify all 10 decision ranges: min ≤ value ≤ max
  - Check packed uint32 encoding correctness

### Phase 3 — Vesting & Growth

**Contracts**: CommunityRoundVesting, TeamVesting, GrowthPool, StKSKDVault
**nSLOC**: 634

**Why third**: Vesting locks ~36% of supply. Errors here = incorrect token release schedules.

**Audit checklist**:
- [ ] **P3.1** CommunityRoundVesting
  - Verify Round 1 (10% TGE, 6mo cliff, 18mo linear) and Round 2 (20%, 3mo, 12mo)
  - Check milestone pro-rata: `(amount × holder.amount) / totalVestingAmount`
  - Division by zero if totalVestingAmount = 0?
  - Verify `receiveMilestoneRewards()` — only GROWTH_POOL_ROLE
  - Check claim functions: claimVested, claimMilestoneBonus, claimAll — no double-claim

- [ ] **P3.2** TeamVesting
  - Verify 9mo cliff, 35mo linear vesting math
  - Check revocation: unvested tokens returned, vested tokens stay claimable
  - Verify `beneficiaries[]` array — unbounded iteration DoS risk?
  - Check `totalAllocated` bookkeeping on create/revoke

- [ ] **P3.3** GrowthPool — milestone incentives
  - Verify permissionless triggers: TGE (5.7%), monthly (4%×17), milestones (1.4-2.8%)
  - Check sequential milestone enforcement (level N requires level N-1)
  - Verify TWAP check prevents flash loan TVL manipulation
  - Check `_distribute()` split: `(amount × tvlShareBps) / 10000`
  - Verify `uint256.max` approval to CommunityVesting — safe?
  - Budget exhaustion: does sum of all releases = totalBudget?

- [ ] **P3.4** StKSKDVault — staking
  - Verify 1:1 stake/unstake (no fee, no slippage)
  - Check weighted average entryTime on stake: `(oldEntry×oldShares + now×newShares) / total`
  - Check partial unstake entryTime shift: `entryTime += (elapsed × shares) / oldShares`
  - Verify transfer hook (C-15 fix): receiver keeps existing entryTime, no dilution
  - Check uint64 timestamp casting safety

### Phase 4 — Revenue & Utility

**Contracts**: DaoRevenueSplitter, BasketRevenueSplitter, SupplyAdjustment, Basket4626, KSKD
**nSLOC**: 597

**Why last**: Revenue distribution is downstream. Still critical for fund safety.

**Audit checklist**:
- [ ] **P4.1** DaoRevenueSplitter
  - Dynamic BPS divisor: if `votersBps + buybackBps + coreBps > 10000`, divisor scales up
  - Treasury gets remainder after 3 divisions — verify rounding doesn't leak value
  - Check governance parameter refresh from strategy
  - Verify pause/unpause access control

- [ ] **P4.2** Basket4626 — multi-asset vault
  - Virtual shares (1000) + virtual assets (1) — verify inflation attack protection
  - Check asymmetry: `redeemProRata()` uses actual totalSupply, not virtual
  - Verify `totalAssets()` unchecked arithmetic safety
  - Check zero-price token handling (skipped in sum, blocks deposit if all zero)
  - Verify `allowToken()` disabling mechanism

- [ ] **P4.3** SupplyAdjustment — buyback & burn
  - Oracle price dependency: `assetPrice` and `kskdPrice` — revert if 0
  - Slippage formula: `fairKskd × (10000 - slippageBps) / 10000`
  - Sentinel circuit breaker — DoS vector?
  - Verify keeper must approve+transfer KSKD (no direct mint)
  - Check decimal normalization across different assets

- [ ] **P4.4** BasketRevenueSplitter
  - Fully permissionless, no roles
  - Verify `splitRevenue()` — ETH wrapping + BPS split + basket deposit
  - Check `SPLIT_PERCENTAGE_RECIPIENT_A` bounds (1-9999)

- [ ] **P4.5** KSKD token
  - Verify constructor allocations sum to 100% (39 + 23.26 + 12.5 + 25.24 = 100%)
  - Verify burn is permissionless (burns msg.sender's tokens only)
  - No mint function post-deploy

### Phase 5 — Cross-Cutting Concerns

These span all contracts:

- [ ] **P5.1** Access control audit — map every role, every modifier, every initialization guard
- [ ] **P5.2** Reentrancy analysis — verify all external calls follow CEI or use ReentrancyGuard
- [ ] **P5.3** Integer overflow/underflow — BPS multiplications, epoch arithmetic, unchecked blocks
- [ ] **P5.4** Front-running analysis — permissionless triggers, MEV extraction potential
- [ ] **P5.5** Initialization order — verify deployment sequence doesn't create race conditions
- [ ] **P5.6** Token accounting invariants — total minted = total distributed across all contracts
- [ ] **P5.7** Epoch boundary edge cases — what happens at exact epoch transitions?

---

## 3. Methodology per Contract

For each contract in each phase:

1. **Read** — Full line-by-line review
2. **Map** — State transitions, external calls, trust boundaries
3. **Attack** — For each function: what can an adversary do?
4. **Verify math** — Every division, every BPS calc, every multiplication order
5. **Check access** — Who can call what, and what happens if they shouldn't
6. **Write findings** — Severity (Critical/High/Medium/Low/Info), PoC where applicable
7. **Cross-reference tests** — Does the test suite cover this scenario?

---

## 4. Deliverables

1. **Finding reports** — per-contract, with severity, description, PoC, recommendation
2. **Summary report** — aggregated findings, risk assessment, architecture recommendations
3. **Committed to branch** — all findings tracked in the repository

---

## 5. Estimated Effort Distribution

| Phase | Contracts | nSLOC | % of effort |
|-------|-----------|-------|-------------|
| P1 Critical Core | 3 | 1,502 | 35% |
| P2 Governance & Emissions | 4 | 462 | 20% |
| P3 Vesting & Growth | 4 | 634 | 20% |
| P4 Revenue & Utility | 5 | 597 | 15% |
| P5 Cross-Cutting | all | — | 10% |
