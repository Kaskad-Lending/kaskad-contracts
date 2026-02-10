# Phase 1 Audit Report — Critical Financial Core

**Contracts**: KaskadRewardsController, KaskadActivityTracker, KaskadStrategy
**nSLOC**: 1,502 (45% of audit scope)
**Date**: 2026-02-10

---

## Executive Summary

Phase 1 covers the reward distribution pipeline — the three most interconnected contracts in the system. We identified **2 High**, **8 Medium**, **9 Low**, and **6 Informational** findings.

The two most impactful issues are:
1. **TVL voting weight is architecturally dead** during governance windows (KaskadStrategy)
2. **Post-transfer balance used for historical reward calculation** (KaskadActivityTracker) — users can inflate past-epoch rewards by depositing at epoch boundaries

---

## Findings Summary

| ID | Severity | Contract | Title |
|----|----------|----------|-------|
| P1-H-01 | **HIGH** | KaskadStrategy | TVL component always zero during governance voting |
| P1-H-02 | **HIGH** | KaskadActivityTracker | Post-transfer balance used for historical epoch rewards |
| P1-M-01 | **MEDIUM** | KaskadRewardsController | Recycled-to-next-epoch tokens permanently locked |
| P1-M-02 | **MEDIUM** | KaskadRewardsController | Late `recordUndistributed()` on recycled epochs — stuck tokens |
| P1-M-03 | **MEDIUM** | KaskadRewardsController | `_maybeDistributePreviousEpoch()` only looks back 1 epoch |
| P1-M-04 | **MEDIUM** | KaskadActivityTracker | Epoch 0 snapshot overwritten repeatedly during epoch 1 |
| P1-M-05 | **MEDIUM** | KaskadActivityTracker | Unguarded `handleAction` enables forced eligibility reset |
| P1-M-06 | **MEDIUM** | KaskadActivityTracker | Skipped epochs collapse all rewards into single eligibility check |
| P1-M-07 | **MEDIUM** | KaskadStrategy | `initialize()` lacks access control — frontrun risk |
| P1-M-08 | **MEDIUM** | KaskadStrategy | `applyDecision` performs no bounds validation |
| P1-L-01 | LOW | KaskadRewardsController | Claim functions lack `nonReentrant` |
| P1-L-02 | LOW | KaskadRewardsController | Misleading error codes in constructor |
| P1-L-03 | LOW | KaskadRewardsController | No zero-address check for `pauser` |
| P1-L-04 | LOW | KaskadRewardsController | Stub functions silently succeed |
| P1-L-05 | LOW | KaskadRewardsController | `recycleUndistributed` always burns KSKD regardless of reward |
| P1-L-06 | LOW | KaskadActivityTracker | `uint128` truncation of reward index without SafeCast |
| P1-L-07 | LOW | KaskadActivityTracker | `closeUserEpochs` fully permissionless |
| P1-L-08 | LOW | KaskadStrategy | `lifetimeVotes` unbounded growth — governance centralization |
| P1-L-09 | LOW | KaskadStrategy | Oracle sentinel failure bricks voting and sync |
| P1-I-01 | INFO | KaskadRewardsController | Dead code: `_underlyingByAToken` mapping unused |
| P1-I-02 | INFO | KaskadRewardsController | Inconsistent SafeCast usage |
| P1-I-03 | INFO | KaskadActivityTracker | Contradictory comments on balance timing |
| P1-I-04 | INFO | KaskadActivityTracker | Linear search O(n) in `_findNextSnapshot` |
| P1-I-05 | INFO | KaskadStrategy | `setActivityTracker` is irreversible |
| P1-I-06 | INFO | KaskadStrategy | `phi` can be set to zero |

---

## Detailed Findings

### P1-H-01: TVL Component Always Zero During Governance Voting

**Severity**: HIGH
**Contract**: KaskadStrategy.sol
**Lines**: 217-256

**Description**: `_calculateTvlComponent()` reads the epoch from `governor.currentEpoch()`, which returns the *new* epoch during the voting window. Since voting occurs during the first 7 days of a new epoch, the maximum possible uptime is `7/30 = 23.3%`. The supplier threshold is 90% and borrower threshold is 55%. Neither can be met.

**Proof**: Governor's `vote()` requires `block.timestamp >= end(epoch)`, so `currentEpoch() = epoch + 1`. Max uptime in the new epoch: `(7 days × 10000) / 30 days = 2333 bps < 5500 bps (borrower) < 9000 bps (supplier)`.

**Impact**: All governance voting power derives exclusively from the loyalty term (KSKD staking + vote history). The entire TVL calculation is dead code during governance. This either contradicts design intent or represents massive unnecessary computation.

**Recommendation**: Use the *previous* epoch (the one being voted on) for uptime evaluation in `votingWeight()`, where users had the full 30 days to accumulate uptime.

---

### P1-H-02: Post-Transfer Balance Used for Historical Epoch Rewards

**Severity**: HIGH
**Contract**: KaskadActivityTracker.sol
**Lines**: 240-246

**Description**: `_closeForAsset()` reads `IScaledBalanceToken(asset).scaledBalanceOf(user)` from on-chain storage to calculate rewards for past epochs. In standard Aave v3, `_mintScaled()` updates both `_totalSupply` and user balance in storage **before** calling `handleAction`. The `handleAction` signature includes a `userBalance` parameter (the pre-transfer balance), but KaskadActivityTracker ignores it (line 110: unnamed `uint256`).

**Attack scenario**:
1. Wait for epoch boundary (epoch N → N+1)
2. Deposit large amount → triggers `handleAction` → closes epoch N with **inflated** post-deposit balance
3. Withdraw immediately → epoch N already closed, no negative impact
4. Repeat each epoch

Conversely, a user who withdraws receives fewer rewards than deserved for past epochs.

**Caveat**: If Kaskad modified Aave's `IncentivizedERC20` to call `handleAction` before `_mint`, this does not apply. The contradictory comments (line 126 vs 383) suggest this wasn't verified.

**Recommendation**: Use the `userBalance` parameter passed by Aave (pre-transfer balance) instead of reading from storage. Add a test proving which balance is active at `handleAction` time.

---

### P1-M-01: Recycled-to-Next-Epoch Tokens Permanently Locked

**Severity**: MEDIUM
**Contract**: KaskadRewardsController.sol
**Lines**: 161-163

**Description**: When undistributed rewards are recycled, a portion (`toNextEpochBps`) is designated for the next epoch via `recycledForEpoch[epoch + 1][reward]`. However, no mechanism reads this mapping to incorporate the tokens into the next epoch's distribution. `EmissionManager.configureAssets()` only uses `vault.epochEmission()`. The tokens remain in the controller's balance indefinitely.

**Impact**: Over 35 epochs, a significant amount of KSKD accumulates as orphaned value — neither distributed nor burned.

**Recommendation**: Either integrate `recycledForEpoch` into the emission manager's distribution logic, or burn 100% of undistributed tokens.

---

### P1-M-02: Late `recordUndistributed()` on Already-Recycled Epochs

**Severity**: MEDIUM
**Contract**: KaskadRewardsController.sol
**Lines**: 286-294

**Description**: `recordUndistributed()` has no guard against writing to already-recycled epochs. If a long-inactive user triggers lazy epoch processing after recycling has occurred, the newly recorded undistributed tokens can never be recycled (the `epochRecycled` flag is already set). They are permanently stuck.

**Recommendation**: Check if epoch is already recycled. If so, either revert, handle inline, or route directly to burn.

---

### P1-M-03: `_maybeDistributePreviousEpoch()` Only Looks Back 1 Epoch

**Severity**: MEDIUM
**Contract**: KaskadRewardsController.sol
**Lines**: 129-139

**Description**: Only recycles/distributes for `currentEpoch - 1`. If no claims occur for multiple epochs, earlier epochs' undistributed tokens are not auto-recycled, and emissions require `DISTRIBUTOR_ROLE` to catch up.

**Recommendation**: Iterate from last processed epoch to `currentEpoch - 1` with a gas-bounded loop, or expose a permissionless catch-up function.

---

### P1-M-04: Epoch 0 Snapshot Overwritten Repeatedly

**Severity**: MEDIUM
**Contract**: KaskadActivityTracker.sol
**Lines**: 361-367

**Description**: `lastSnapshotEpoch == 0` is used as sentinel for "no snapshot taken". After snapshotting epoch 0, the value is still 0 — indistinguishable from the sentinel. During epoch 1, every `handleAction` re-invokes `_snapshotEpoch`, advancing the global index and overwriting epoch 0's snapshot with increasingly larger values. Rewards leak from epoch 1 into epoch 0.

**Impact**: Timing-dependent unfair distribution. Users who close epoch 0 later get more than those who close earlier.

**Recommendation**: Use `type(uint256).max` as sentinel, or add a separate `bool` flag.

---

### P1-M-05: Unguarded `handleAction` Enables Forced Eligibility Reset

**Severity**: MEDIUM
**Contract**: KaskadRewardsController.sol → KaskadActivityTracker.sol
**Lines**: RewardsController 593-606

**Description**: `KaskadRewardsController.handleAction()` has **no access control**. An attacker deploys a contract implementing `IScaledBalanceToken`, then calls `handleAction` from it. While the unregistered asset produces no reward processing, it still triggers `STRATEGY.syncParticipation(user)`. If the user's collateral temporarily dips below threshold (price volatility), the attacker can front-run to reset the user's eligibility clock.

**Impact**: Targeted reward griefing — user loses accumulated uptime and must re-qualify.

**Recommendation**: Restrict `handleAction` callers to registered asset tokens (check `msg.sender` against `_assetsList`).

---

### P1-M-06: Skipped Epochs Collapse Into Single Eligibility Check

**Severity**: MEDIUM
**Contract**: KaskadActivityTracker.sol
**Lines**: 394

**Description**: When multiple epochs pass without interaction, `_snapshotEpoch` only records a snapshot for `currentEpoch - 1`. All accumulated rewards from skipped epochs are attributed to this single snapshot. Eligibility is checked only for that one epoch.

**Example**: User eligible in epochs 0-3, ineligible in epoch 4. No interaction until epoch 5. Snapshot written to epoch 4 only. Eligibility check for epoch 4 fails → ALL rewards from epochs 0-4 go to undistributed pool.

**Recommendation**: Snapshot each missed epoch individually (gas-bounded), or ensure keeper bots maintain regular interactions.

---

### P1-M-07: `initialize()` Lacks Access Control

**Severity**: MEDIUM
**Contract**: KaskadStrategy.sol
**Lines**: 175-184

**Description**: `initialize()` uses `initializer` modifier but no access control. Between deployment and initialization, anyone can front-run with a malicious `governor` and `stKskdVault`.

**Recommendation**: Add `onlyRole(DEFAULT_ADMIN_ROLE)`, or use atomic deploy+init.

---

### P1-M-08: `applyDecision` Has No Bounds Validation

**Severity**: MEDIUM
**Contract**: KaskadStrategy.sol
**Lines**: 327-380

**Description**: Accepts any `uint16 valueBps` without checking `DecisionParams` bounds. While the governor validates during voting, no defense-in-depth exists in the strategy itself. A governor bug could push out-of-range values.

**Example**: `supplierUptimeThresholdBps = 0` → every supplier eligible regardless of uptime. `supplierUptimeThresholdBps = 10001` → no supplier ever eligible.

**Recommendation**: Mirror `DecisionParams` bounds in `applyDecision`.

---

### P1-L-01: Claim Functions Lack `nonReentrant`

**Severity**: LOW
**Contract**: KaskadRewardsController.sol

All four claim functions make multiple external calls but lack `nonReentrant`, unlike `recycleUndistributed()`. CEI is followed, but defense-in-depth is missing.

---

### P1-L-02: Misleading Error Codes in Constructor

**Severity**: LOW
**Contract**: KaskadRewardsController.sol, Lines 109-111

`strategy` and `kskdToken` zero-address checks revert with `OracleZeroAddress()`.

---

### P1-L-03: No Zero-Address Check for `pauser`

**Severity**: LOW
**Contract**: KaskadRewardsController.sol, Line 115

If `pauser = address(0)`, pause/unpause permanently disabled.

---

### P1-L-04: Stub Functions Silently Succeed

**Severity**: LOW
**Contract**: KaskadRewardsController.sol, Lines 574-581

`setClaimer`, `setTransferStrategy`, `setRewardOracle` are empty no-ops. Should revert like `claimRewardsOnBehalf`.

---

### P1-L-05: `recycleUndistributed` Always Burns KSKD Regardless of Reward

**Severity**: LOW
**Contract**: KaskadRewardsController.sol, Lines 301-326

Always calls `KSKD_TOKEN.burn()` even if `reward != KSKD`. Should restrict or generalize.

---

### P1-L-06: `uint128` Truncation Without SafeCast

**Severity**: LOW
**Contract**: KaskadActivityTracker.sol, Lines 222, 326, 493

`ur.userIndex = uint128(REWARDS.getRewardIndex(...))` — silent truncation if index exceeds `type(uint128).max`.

---

### P1-L-07: `closeUserEpochs` Fully Permissionless

**Severity**: LOW
**Contract**: KaskadActivityTracker.sol, Line 229

Anyone can close epochs for any user. Can be timed to dilute index during flash-loan-inflated totalSupply.

---

### P1-L-08: `lifetimeVotes` Unbounded Growth

**Severity**: LOW
**Contract**: KaskadStrategy.sol, Lines 316-318

Vote history grows linearly without cap. After ~8 years (1000 votes), vote-history term dominates all other voting weight components 10x, creating strong incumbency advantage.

---

### P1-L-09: Oracle Sentinel Failure Bricks Voting

**Severity**: LOW
**Contract**: KaskadStrategy.sol, Lines 603-607

During L2 sequencer downtime, `syncParticipation()`, `votingWeight()`, and `getProtocolTVL()` all revert. Governance becomes impossible.

---

### P1-I-01: Dead Code — `_underlyingByAToken` Mapping Unused

**Contract**: KaskadRewardsController.sol, Line 71

---

### P1-I-02: Inconsistent SafeCast Usage

**Contract**: KaskadRewardsController.sol, Line 282 vs 469

`recordAccruedReward` uses SafeCast; `_claimRewards` uses unchecked cast.

---

### P1-I-03: Contradictory Comments on Balance Timing

**Contract**: KaskadActivityTracker.sol, Lines 126 vs 383

Line 126: "handleAction called BEFORE balance update." Line 383: "totalSupply is already updated." These are mutually inconsistent for standard Aave v3.

---

### P1-I-04: Linear Search O(n) in `_findNextSnapshot`

**Contract**: KaskadActivityTracker.sol, Line 332

Unbounded linear iteration from `fromEpoch` to `toEpoch`. Practically bounded (~100 epochs = 8 years).

---

### P1-I-05: `setActivityTracker` Irreversible

**Contract**: KaskadStrategy.sol, Lines 187-194

One-shot setter. No upgrade path without full redeployment.

---

### P1-I-06: `phi` Can Be Set to Zero

**Contract**: KaskadStrategy.sol, Lines 196-207

Admin can disable vote-history component entirely. Likely intentional.

---

## Positive Observations

### KaskadRewardsController
- **Double-claim prevention is sound** — accrued decremented before transfer
- **Idempotent epoch processing** — flag-based guards on recycling and distribution
- **Rounding favors protocol** — `(userBalance × indexDelta) / assetUnit` truncates down
- **Permissionless recycling** — prevents undistributed tokens from being access-controlled

### KaskadActivityTracker
- **Flash-loan-resistant TWAP** — accumulates previous TVL value, not current
- **Double-close prevention** — `lastClaimedEpoch >= currentEpoch` guard
- **Proper initialization** — captures global index at first interaction, no retroactive claims
- **Eligibility finalized before reset** — rewards not lost during transitions

### KaskadStrategy
- **Correct division-by-zero guards** — all denominator paths checked
- **Sound cooldown architecture** — 1h cooldown + Aave handleAction hook = no flash-loan voting
- **Saturating timeBoost** — mathematically bounded, no overflow
- **Immutable critical references** — reduces admin manipulation surface

---

*Phase 1 complete. Proceed to Phase 2 (Governance & Emissions).*
