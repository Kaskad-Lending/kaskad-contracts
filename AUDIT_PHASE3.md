# Phase 3 Audit Report — Vesting & Growth

**Contracts**: CommunityRoundVesting, TeamVesting, GrowthPool, StKSKDVault
**nSLOC**: 634 (19% of audit scope)
**Date**: 2026-02-10

---

## Executive Summary

Phase 3 covers the vesting mechanics and staking vault — contracts locking ~36% of total KSKD supply. We identified **1 High**, **5 Medium**, **7 Low**, and **5 Informational** findings.

The most critical issue: **GrowthPool's TVL share tokens are sent to the RewardsController with no hook or accounting integration** — the tokens are permanently orphaned and never reach TVL participants.

---

## Findings Summary

| ID | Severity | Contract | Title |
|----|----------|----------|-------|
| P3-H-01 | **HIGH** | GrowthPool | TVL share tokens orphaned in RewardsController — never distributed |
| P3-M-01 | **MEDIUM** | CommunityRoundVesting | Unbounded `vestingHolders` loop DoS in `receiveMilestoneRewards` |
| P3-M-02 | **MEDIUM** | StKSKDVault | Transfer to existing staker preserves entryTime — time-boost gaming |
| P3-M-03 | **MEDIUM** | GrowthPool | Budget utilization caps at 89.1% — 10.9% permanently locked |
| P3-M-04 | **MEDIUM** | StKSKDVault | ERC20 transfers bypass emergency pause |
| P3-M-05 | **MEDIUM** | CommunityRoundVesting | `initialize()` lacks access control — front-running risk |
| P3-L-01 | LOW | GrowthPool | `canTriggerMilestone` uses `cachedTVL()` while trigger uses TWAP |
| P3-L-02 | LOW | CommunityRoundVesting | Milestone pro-rata rounding dust permanently orphaned |
| P3-L-03 | LOW | TeamVesting | `beneficiaries` array never cleaned on revocation |
| P3-L-04 | LOW | TeamVesting | `revokeVesting` silently no-ops on already-revoked schedules |
| P3-L-05 | LOW | TeamVesting / CommunityRoundVesting | No allocation vs contract balance validation |
| P3-L-06 | LOW | GrowthPool | Month 0 and TGE triggerable in same block — 9.7% front-loaded |
| P3-L-07 | LOW | GrowthPool | No sweep function for excess or permanently locked tokens |
| P3-I-01 | INFO | CommunityRoundVesting | Milestone bonus immediately claimable — no vesting schedule |
| P3-I-02 | INFO | TeamVesting | `getBeneficiaries()` returns unbounded array — view-only DoS |
| P3-I-03 | INFO | CommunityRoundVesting | No revocation mechanism (unlike TeamVesting) |
| P3-I-04 | INFO | GrowthPool | Uses 30-day epochs as "months" — semantically misleading |
| P3-I-05 | INFO | StKSKDVault | Self-transfer loses accumulated entryTime |

---

## Detailed Findings

### P3-H-01: TVL Share Tokens Orphaned in RewardsController

**Severity**: HIGH
**Contract**: GrowthPool.sol, lines 212-215

**Description**: `_distribute()` sends the TVL share of each release directly to the RewardsController via `safeTransfer`:

```solidity
// Line 212-214
// Send TVL share to RewardsController (adds to epoch emissions pool)
if (toTvl > 0) {
    kskd.safeTransfer(rewardsController, toTvl);
}
```

The comment claims this "adds to epoch emissions pool", but the RewardsController has **no mechanism to incorporate externally received tokens**. Its distribution is entirely driven by `emissionPerSecond` configured by the EmissionManager, which derives rates exclusively from `KSKDEmissionVault.epochEmission()`. The GrowthPool tokens increase the controller's balance but are never assigned to any user's `rewardsAccrued`.

**Token flow analysis**:
1. GrowthPool → `safeTransfer` → RewardsController (tokens arrive)
2. RewardsController distributes based on `emissionPerSecond × elapsed × userShare / totalSupply`
3. `emissionPerSecond` is set by EmissionManager from vault emissions only
4. GrowthPool tokens have no pathway into `emissionPerSecond` or any accrual index
5. `recycleUndistributed` only operates on epoch-tracked undistributed amounts — GrowthPool tokens are not tracked
6. No sweep function exists on RewardsController

**Impact**: With `tvlShareBps` at the governance default (likely 50-60%), approximately half of all GrowthPool distributions are permanently lost. Over the full lifecycle: `totalBudget × 89.1% × tvlShareBps / 10000` tokens orphaned.

**Recommendation**: Either (a) expose a function on RewardsController that accepts bonus tokens and adds them to the current epoch's emission, or (b) route the TVL share through EmissionManager so it's incorporated into `configureAssets`, or (c) distribute the TVL share directly to eligible users via a separate claim mechanism.

---

### P3-M-01: Unbounded `vestingHolders` Loop DoS in `receiveMilestoneRewards`

**Severity**: MEDIUM
**Contract**: CommunityRoundVesting.sol, lines 156-164

**Description**: `receiveMilestoneRewards` iterates over the entire `vestingHolders` array:

```solidity
uint256 holdersCount = vestingHolders.length;
for (uint256 i = 0; i < holdersCount; i++) {
    address holder = vestingHolders[i];
    VestingSchedule storage schedule = schedules[holder];
    uint256 share = (amount * schedule.totalAmount) / totalVestingAmount;
    schedule.milestoneBonus += share;
}
```

Each iteration involves: 1 cold SLOAD (address), 2 cold SLOADs (schedule fields), 1 multiplication, 1 division, 1 SSTORE. Cost: ~22,000 gas per holder (cold) or ~5,000 (warm).

Community rounds typically have many participants. At **~1,500 holders**, this function exceeds 30M gas (typical L2 block gas limit). Since GrowthPool calls `receiveMilestoneRewards` from within `_distribute()`, which is called by all three trigger functions, **all GrowthPool distributions to the vested share would be permanently bricked**.

**Impact**: If holder count grows large enough, all milestone, monthly, and TGE distributions to vested holders become impossible. The entire vested share of GrowthPool is lost.

**Recommendation**: Replace the push-based pro-rata distribution with a pull-based pattern using a global `milestoneIndex` that each user claims against (similar to the RewardsController's index-based approach).

---

### P3-M-02: Transfer to Existing Staker Preserves entryTime — Time-Boost Gaming

**Severity**: MEDIUM
**Contract**: StKSKDVault.sol, lines 120-124

**Description**: The C-15 fix prevents entryTime dilution on incoming transfers by keeping the receiver's existing entryTime unchanged:

```solidity
// Only initialize entryTime for new recipients
if (entryTime[to] == 0) {
    entryTime[to] = uint64(block.timestamp);
}
// If entryTime[to] != 0, keep their existing accumulated time
```

While this correctly prevents dilution attacks, it creates the opposite exploit — **time-boost gaming**:

**Attack scenario**:
1. Alice stakes 1 KSKD at time T₀
2. Wait 365 days → Alice has 1 stKSKD with `holdingDuration = 365 days`
3. Bob stakes 1,000,000 KSKD at T₀ + 365 days
4. Bob transfers 1,000,000 stKSKD to Alice
5. Alice now has 1,000,001 stKSKD with `entryTime = T₀` (unchanged)
6. Alice's `timeBoost` in KaskadStrategy is calculated on her full 1M+ balance as if held for 365 days

**Impact**: In the KaskadStrategy loyalty component, `timeBoost = (duration × MAX_BOOST) / (duration + HALF_LIFE)`. By gaming entryTime, a user's loyalty-based voting weight is artificially inflated. This compounds with P1-H-01 (TVL component dead during voting) — governance is dominated by loyalty, making this gaming vector even more impactful.

**Recommendation**: On transfer receipt, compute a weighted average entryTime for the receiver: `newEntry = (oldEntry × oldShares + block.timestamp × incomingShares) / (oldShares + incomingShares)`. This balances dilution protection with time-boost prevention.

---

### P3-M-03: Budget Utilization Caps at 89.1% — 10.9% Permanently Locked

**Severity**: MEDIUM
**Contract**: GrowthPool.sol

**Description**: Sum of all possible releases:

| Category | BPS | Count | Total BPS |
|----------|-----|-------|-----------|
| TGE | 570 | 1 | 570 |
| Monthly | 400 | 17 | 6,800 |
| Milestone small (L1-3) | 140 | 3 | 420 |
| Milestone large (L4-7) | 280 | 4 | 1,120 |
| **Total** | | | **8,910** |

Maximum budget utilization: **89.1%**. The remaining **10.9%** of `totalBudget` can never be released. With no sweep or recovery function, these tokens are permanently locked in the contract.

**Budget locked**: `totalBudget × 10.9% / 100`. For a 232.6M KSKD budget (23.26% of 1B), this is **~25.35M KSKD permanently locked**.

**Impact**: Significant token value destruction. The `remainingBudget()` view function would perpetually show ~10.9% remaining, which is misleading.

**Recommendation**: Either (a) adjust release rates to sum to 10,000 BPS, or (b) add an admin sweep function for tokens remaining after all releases are exhausted, or (c) document this as an intentional deflationary mechanism.

---

### P3-M-04: ERC20 Transfers Bypass Emergency Pause

**Severity**: MEDIUM
**Contract**: StKSKDVault.sol

**Description**: `stake()` and `unstake()` both enforce `whenNotPaused`, but the ERC20 `transfer()` and `transferFrom()` functions inherited from OpenZeppelin's ERC20 have **no pause check**. The `_update()` override does not check pause status either.

During an emergency pause:
- Users cannot stake (blocked)
- Users cannot unstake (blocked)
- Users **can** transfer stKSKD freely between addresses

**Impact**: If the protocol pauses staking due to a discovered vulnerability (e.g., in entryTime accounting), attackers can still manipulate entryTime via transfers. The pause is incomplete — it protects the KSKD↔stKSKD boundary but not the stKSKD movement itself.

**Recommendation**: Add `whenNotPaused` to the `_update()` override for transfer operations (when `from != address(0) && to != address(0)`).

---

### P3-M-05: CommunityRoundVesting `initialize()` Lacks Access Control

**Severity**: MEDIUM
**Contract**: CommunityRoundVesting.sol, lines 77-80

**Description**: `initialize()` uses only the `initializer` modifier with no role check:

```solidity
function initialize(address growthPool) external initializer {
    if (growthPool == address(0)) revert ZeroAddress();
    _grantRole(GROWTH_POOL_ROLE, growthPool);
}
```

Between deployment and initialization, anyone can front-run and set an arbitrary address as `GROWTH_POOL_ROLE`. The `initializer` flag is then burned, preventing the legitimate call.

**Mitigation factor**: The admin holds `DEFAULT_ADMIN_ROLE` and can manually call `grantRole(GROWTH_POOL_ROLE, realGrowthPool)` to recover. However, the attacker's address also retains `GROWTH_POOL_ROLE` (admin must explicitly revoke it), and deployment scripts relying on `initialize()` would fail silently.

**Impact**: Same pattern as P1-M-07 and P2-M-04. Deployment race condition that can be worked around but adds operational risk.

**Recommendation**: Add `onlyRole(ADMIN_ROLE)` to `initialize()`, or use atomic deploy+init.

---

### P3-L-01: `canTriggerMilestone` Uses Different TVL Source Than `triggerMilestone`

**Severity**: LOW
**Contract**: GrowthPool.sol, lines 260 vs 174

**Description**: The view function `canTriggerMilestone` checks `strategy.cachedTVL()` (line 260), while the actual `triggerMilestone` checks `twapOracle.getTwapTVL()` (line 174). These are different values — `cachedTVL` is a point-in-time snapshot, while TWAP is a time-weighted average.

**Impact**: `canTriggerMilestone` may return `true` when the actual trigger reverts (TVL spike above threshold that TWAP hasn't caught up to), or `false` when the trigger would succeed (TVL dipped below threshold but TWAP still reflects higher average).

**Recommendation**: Use `twapOracle.getTwapTVL()` in `canTriggerMilestone` (with a try/catch for the `hasTwapHistory` check).

---

### P3-L-02: Milestone Pro-Rata Rounding Dust Permanently Orphaned

**Severity**: LOW
**Contract**: CommunityRoundVesting.sol, lines 162-163

Each `receiveMilestoneRewards` call distributes `(amount * schedule.totalAmount) / totalVestingAmount` per holder. Due to integer division truncation, `sum(shares) ≤ amount - (holdersCount - 1)` in the worst case. The dust remains in the contract, attributed to no holder, with no recovery mechanism.

**Impact**: Negligible per call (~`holdersCount` wei), but accumulates over many milestone distributions. Practically insignificant.

---

### P3-L-03: TeamVesting `beneficiaries` Array Never Cleaned on Revocation

**Severity**: LOW
**Contract**: TeamVesting.sol, lines 112-129

`revokeVesting` modifies `totalAmount` and sets `revoked = true`, but the beneficiary address remains in the `beneficiaries` array. The array grows monotonically. `getBeneficiaries()` returns stale/revoked entries with no way to distinguish them.

---

### P3-L-04: TeamVesting `revokeVesting` Silently No-Ops on Already-Revoked Schedules

**Severity**: LOW
**Contract**: TeamVesting.sol, lines 112-129

If called on an already-revoked schedule: `vested = schedule.totalAmount` (since `revoked = true`), `unvested = totalAmount - vested = 0`, and the function does nothing — no revert, no event. This can mask operational errors.

**Recommendation**: Add `require(!schedule.revoked, "Already revoked")`.

---

### P3-L-05: No Allocation vs Contract Balance Validation

**Severity**: LOW
**Contracts**: TeamVesting.sol, CommunityRoundVesting.sol

Both contracts allow admin to create vestings via `createVesting`/`createVestingBatch` without verifying `totalAllocated ≤ kskd.balanceOf(address(this))`. If admin over-allocates, later claims silently revert due to insufficient balance.

**Recommendation**: Add a balance check in `createVesting`: `require(totalAllocated + amount <= kskd.balanceOf(address(this)))`.

---

### P3-L-06: Month 0 and TGE Triggerable in Same Block — 9.7% Front-Loaded

**Severity**: LOW
**Contract**: GrowthPool.sol, lines 133-163

`triggerTGE()` and `triggerMonthlyRelease(0)` can both be called at deployment time. `current()` returns 0 at deploy, and `month > currentMonth` (line 153: `0 > 0`) is false, so month 0 passes. Combined with TGE (5.7%), **9.7% of totalBudget** is releasable in the first block.

**Impact**: Not exploitable (permissionless triggers benefit all recipients equally), but front-loads token release faster than the implied monthly schedule suggests.

---

### P3-L-07: No Sweep Function for Locked Tokens

**Severity**: LOW
**Contract**: GrowthPool.sol

With 10.9% of budget unreachable (P3-M-03) and no admin sweep function, tokens are permanently locked. Additionally, any tokens sent to the contract beyond `totalBudget` (e.g., by accident) are also unrecoverable.

---

### P3-I-01: Milestone Bonus Immediately Claimable

**Contract**: CommunityRoundVesting.sol

`claimMilestoneBonus()` has no cliff or vesting schedule. A holder who hasn't passed their vesting cliff can still immediately claim milestone bonuses. Likely intentional (milestone rewards are a separate stream), but creates a discrepancy in the user experience.

### P3-I-02: `getBeneficiaries()` Returns Unbounded Array

**Contract**: TeamVesting.sol, line 179

`getBeneficiaries()` returns the full `beneficiaries` array. If the array grows large, this view function may exceed gas limits for off-chain callers. Not exploitable on-chain.

### P3-I-03: No Revocation Mechanism in CommunityRoundVesting

**Contract**: CommunityRoundVesting.sol

Unlike TeamVesting which has `revokeVesting`, CommunityRoundVesting has no mechanism to revoke a vesting schedule. Once created, a schedule is permanent. `totalVestingAmount` can only increase, never decrease. Likely a design choice (community investors have stronger guarantees than team members).

### P3-I-04: GrowthPool Uses Epochs as "Months"

**Contract**: GrowthPool.sol, line 152

`triggerMonthlyRelease` uses `current()` (30-day epochs from EpochConfig) as "month" index. This is 30 calendar days, not calendar months (28-31 days). Semantically misleading for off-chain UX, but functionally consistent with the protocol's epoch system.

### P3-I-05: Self-Transfer Loses Accumulated entryTime

**Contract**: StKSKDVault.sol, lines 105-127

If a user calls `transfer(self, amount)`, the sender logic shifts `entryTime` forward (losing accumulated time), but the receiver logic sees `entryTime[to] != 0` and does nothing. Net effect: user loses proportional accumulated time for a no-op transfer. Edge case, not exploitable, but unexpected.

---

## Positive Observations

### CommunityRoundVesting
- **Correct vesting math** — Round 1 (10% TGE, 6mo cliff, 18mo linear) and Round 2 (20%, 3mo, 12mo) are correctly implemented with clear constant definitions
- **Double-claim prevention is sound** — `claimedAmount` and `milestoneClaimed` are incremented before transfer in all claim paths
- **CEI consistently followed** — State mutations precede all `safeTransfer` calls
- **`nonReentrant` on all claim functions** — Defense-in-depth against reentrancy

### TeamVesting
- **Clean revocation logic** — `totalAmount` is reduced to vested portion, `revoked` flag makes `_vestedAmount` return full remaining allocation. Beneficiary can always claim what they earned
- **Correct `totalAllocated` bookkeeping** — Revocation subtracts only unvested portion. Accounting remains consistent
- **Sound linear vesting math** — `(totalAmount * timeInVesting) / VESTING_DURATION` with proper cliff check. No rounding concerns at 18 decimals

### GrowthPool
- **Robust sequential milestone enforcement** — Loop check `milestoneReleased[i]` for all `i < level` prevents skipping
- **Flash-loan-resistant milestone triggers** — Uses TWAP oracle, not spot TVL
- **Budget guard on every release** — `releasedTotal + amount > totalBudget` prevents over-release
- **Permissionless design reduces liveness risk** — No privileged actor required for distributions
- **Immutable references** — All external contract addresses are immutable, reducing admin manipulation surface

### StKSKDVault
- **1:1 ratio eliminates share price manipulation** — No virtual shares, no donation attacks, no inflation vectors
- **C-15 fix correctly prevents dilution attacks** — Test coverage explicitly validates this scenario
- **Sound partial unstake math** — `timeLost = (elapsed * shares) / oldShares` proportionally reduces duration. Entry time shifts forward, never backward
- **Weighted average entryTime on stake** — Mathematically correct: `(oldEntry × oldShares + now × newShares) / (oldShares + newShares)` always produces a value between `oldEntry` and `now`
- **`uint64` timestamp safe for ~584 billion years** — No practical overflow concern
- **Pausable with proper access control** — Only owner can pause/unpause

---

## Cross-References to Phase 1 & 2

- **P3-H-01** (orphaned TVL tokens in RewardsController) relates to Phase 1's RewardsController analysis — the controller has no mechanism to incorporate external token deposits. Only `EmissionManager.configureAssets()` sets distribution rates
- **P3-M-02** (StKSKDVault time-boost gaming) directly amplifies **P1-H-01** (TVL component dead during voting) — since governance weight is loyalty-dominated, gaming `entryTime` has outsized impact on governance outcomes
- **P3-M-05** (initialize front-running) is the third instance of this pattern: **P1-M-07** (KaskadStrategy), **P2-M-04** (EmissionManager, KSKDEmissionVault). Systemic deployment risk across the protocol
- **P3-M-01** (unbounded loop DoS) can permanently brick GrowthPool's vested distribution path — if combined with **P3-H-01** (TVL share orphaned), this could render the entire GrowthPool non-functional

---

## Test Coverage Assessment

| Contract | Tests | Coverage Quality |
|----------|-------|-----------------|
| CommunityRoundVesting | 7 | Adequate — covers cliff, TGE, milestones, access control. Missing: batch create, Round 2, multi-holder pro-rata |
| TeamVesting | 9 | Good — covers cliff, full vest, batch, revocation. Missing: revoke after full vest, revoke already-revoked |
| GrowthPool | 5 | Light — covers TGE, monthly, milestones, budget. Missing: budget exhaustion edge cases, split verification, month boundary |
| StKSKDVault | 11 | Strong — includes C-15 dilution attack test, pause tests, edge cases. Missing: transfer during pause, self-transfer |

---

*Phase 3 complete. Proceed to Phase 4 (Revenue & Utility).*
