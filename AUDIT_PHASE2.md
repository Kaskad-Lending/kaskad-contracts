# Phase 2 Audit Report — Governance & Emissions

**Contracts**: KaskadGovernor, EmissionManager, KSKDEmissionVault, DecisionParams
**nSLOC**: 462 (14% of audit scope)
**Date**: 2026-02-10

---

## Executive Summary

Phase 2 covers the governance pipeline and emission mechanics. We identified **1 High**, **5 Medium**, **10 Low**, and **6 Informational** findings.

The most critical issue: **the EmissionManager hook in `finalizeEpoch` has no try/catch** despite comments claiming otherwise — a single revert in the emission path permanently blocks governance finalization.

---

## Findings Summary

| ID | Severity | Contract | Title |
|----|----------|----------|-------|
| P2-H-01 | **HIGH** | KaskadGovernor | Missing try/catch on EmissionManager hook blocks finalization |
| P2-M-01 | **MEDIUM** | KaskadGovernor | Flash loan voting weight inflation via `syncForVoting` |
| P2-M-02 | **MEDIUM** | DecisionParams / Governor | No-vote fallback uses MIN instead of BASE |
| P2-M-03 | **MEDIUM** | DecisionParams / DaoRevenueSplitter | DAO treasury split params can exceed 100% — no sum enforcement |
| P2-M-04 | **MEDIUM** | EmissionManager / KSKDEmissionVault | Unguarded `initialize()` — front-running risk |
| P2-M-05 | **MEDIUM** | EmissionManager | `configureAssets` rate decoupled from token pull — mismatch risk |
| P2-L-01 | LOW | KaskadGovernor | No quorum — single voter dictates all parameters |
| P2-L-02 | LOW | KaskadGovernor | Missed epoch finalization is permanent and irrecoverable |
| P2-L-03 | LOW | KaskadGovernor | `emissionManager` can be set to non-contract address |
| P2-L-04 | LOW | EmissionManager | Emission split computation is dead code (event-only) |
| P2-L-05 | LOW | EmissionManager | `emissionSplitBps > 10000` causes revert in distribution |
| P2-L-06 | LOW | EmissionManager | Double division truncation in `emissionPerSecond` |
| P2-L-07 | LOW | KSKDEmissionVault | Vault has no admin role — access control permanently frozen |
| P2-L-08 | LOW | KaskadStrategy / DecisionParams | Strategy initial values diverge from DecisionParams BASE |
| P2-L-09 | LOW | KaskadStrategy | Dead code with divergent bounds constants |
| P2-L-10 | LOW | KaskadGovernor | Hardcoded loop bound `10` — enum fragility |
| P2-I-01 | INFO | KaskadGovernor | CEI ordering — `epochFinalized` set after external calls |
| P2-I-02 | INFO | KaskadGovernor | Default to `minBps` on zero participation |
| P2-I-03 | INFO | EmissionManager | `configureAssets` distribution end extends beyond epoch 34 |
| P2-I-04 | INFO | EmissionManager / KSKDEmissionVault | Epoch start synchronization depends on deployment discipline |
| P2-I-05 | INFO | DecisionParams | Missing BASE constants for 5 of 10 parameters |
| P2-I-06 | INFO | KSKDEmissionVault | Rounding dust permanently locked (~5360 wei max) |

---

## Detailed Findings

### P2-H-01: Missing try/catch on EmissionManager Hook Blocks Finalization

**Severity**: HIGH
**Contract**: KaskadGovernor.sol, lines 199-208

**Description**: The comment states *"safe, uses try/catch to never block finalization"*, but the implementation makes a **raw external call** with no try/catch:

```solidity
// Line 199: MISLEADING comment
// Execute epoch hooks (safe, uses try/catch to never block finalization)
_executeEpochHooks(epoch);

// Line 204-208: NO try/catch
function _executeEpochHooks(uint256 epoch) internal {
    if (emissionManager != address(0)) {
        IEmissionManager(emissionManager).maybeDistributeEpoch(epoch);
    }
}
```

Multiple revert paths exist in `maybeDistributeEpoch`: missing `DISTRIBUTOR_ROLE`, `rewardsController == address(0)`, vault logic failures. Any revert permanently blocks finalization for the epoch (see P2-L-02 — only `currentEpoch() - 1` can be finalized).

**Impact**: A single misconfiguration or bug in the emission path makes governance permanently non-functional until admin intervenes. Combined with the 23-day finalization window, this is a critical liveness risk.

**Recommendation**:
```solidity
function _executeEpochHooks(uint256 epoch) internal {
    if (emissionManager != address(0)) {
        try IEmissionManager(emissionManager).maybeDistributeEpoch(epoch) {}
        catch {}
    }
}
```

---

### P2-M-01: Flash Loan Voting Weight Inflation via `syncForVoting`

**Severity**: MEDIUM
**Contract**: KaskadGovernor.sol lines 141-143, KaskadStrategy.sol lines 438-465
**Note**: Currently non-exploitable because TVL component is always zero (P1-H-01). Becomes exploitable once P1-H-01 is fixed.

**Description**: `vote()` calls `strategy.syncForVoting(msg.sender)` which reads the user's **current live** AAVE position into `supplierBase`/`borrowerBase`, but intentionally does NOT update `lastSyncTimestamp`. The cooldown check then passes against the stale timestamp.

**Attack path** (once P1-H-01 is fixed):
1. Maintain a small legitimate AAVE position → get `syncParticipation()` called (sets `lastSyncTimestamp`)
2. Wait 1+ hours for cooldown to expire
3. Flash loan → deposit into AAVE → call `governor.vote()` → weight calculated from inflated position
4. Withdraw → repay flash loan — all in one transaction

**Impact**: Bounded by decision min/max ranges, but with few voters (P2-L-01) a flash loan vote could dictate all 10 parameters.

**Recommendation**: `syncForVoting` should either (a) snapshot from the last legitimate sync, not re-read live position, or (b) update `lastSyncTimestamp` to enforce a two-tx flow.

---

### P2-M-02: No-Vote Fallback Uses MIN Instead of BASE

**Severity**: MEDIUM
**Contract**: KaskadGovernor.sol lines 182-186, DecisionParams.sol

**Description**: When no voter participates for a decision, `finalizeEpoch` defaults to `p.minBps`:

```solidity
uint16 value = p.minBps;
if (totalWeight > 0) {
    value = uint16(sumWeightedValues[epoch][d] / totalWeight);
}
```

For parameters where BASE ≠ MIN, this silently shifts toward the most permissive values:
- `TVL_MIN_SUPPLY_USD`: defaults to $85 instead of intended $100
- `TVL_MIN_SUPPLY_UPTIME_BPS`: defaults to 87.5% instead of intended 90%

**Impact**: Low-participation epochs weaken protocol security parameters without explicit voter approval.

**Recommendation**: Default to BASE values (which represent design intent) rather than MIN values.

---

### P2-M-03: DAO Treasury Split Params Can Exceed 100%

**Severity**: MEDIUM
**Contract**: DecisionParams.sol lines 49-59, DaoRevenueSplitter.sol lines 156-166

**Description**: The three DAO share parameters are voted independently:

| Parameter | Min | Max |
|-----------|-----|-----|
| DAO_TVL_INCENTIVES_SHARE_BPS | 5000 | 8000 |
| DAO_BURN_SHARE_BPS | 1500 | 2000 |
| DAO_KASPA_CORE_SHARE_BPS | 500 | 750 |

Max sum: 8000 + 2000 + 750 = **10750 BPS (107.5%)**. The `DaoRevenueSplitter` handles this with a dynamic divisor:

```solidity
uint256 divisor = totalBps > 10_000 ? totalBps : 10_000;
```

This silently re-normalizes all shares downward. A voter casting 80% for incentives actually gets `8000/10750 = 74.4%`. Treasury residual can be squeezed to zero.

**Impact**: Confusing governance UX. Voters' intent is not accurately reflected in outcomes. Not directly exploitable thanks to the defensive normalization.

**Recommendation**: Enforce `sum ≤ 10000` at vote time or finalization. Alternatively, reduce MAX bounds so their sum cannot exceed 10000.

---

### P2-M-04: Unguarded `initialize()` — Front-Running Risk

**Severity**: MEDIUM
**Contracts**: EmissionManager.sol line 61, KSKDEmissionVault.sol line 48

**Description**: Both `initialize()` functions use only the `initializer` modifier with no access control. Between deployment and initialization:
- **EmissionManager**: attacker sets `rewardsController` to malicious address → intercepts all pulled emissions
- **KSKDEmissionVault**: attacker grants themselves `EMISSION_MANAGER_ROLE` → drains entire emission pool

**Recommendation**: Use atomic deploy+init (factory pattern), or add role-based access control to `initialize()`.

---

### P2-M-05: `configureAssets` Rate Decoupled From Token Pull

**Severity**: MEDIUM
**Contract**: EmissionManager.sol lines 68-113

**Description**: Token pull (`maybeDistributeEpoch`) and rate configuration (`configureAssets`) are completely independent operations with no coordination:

- **Rate set, tokens never pulled**: RewardsController accrues reward debt with no backing tokens → claims revert
- **Stale rate across phases**: Rate from Phase 1 (`pool/117`) persists into Phase 2 where emission doubles (`pool*2/117`)
- **Rate active past epoch 34**: `distributionEnd = end(current() + 12)` can extend beyond the emission schedule

**Recommendation**: Combine token pull and rate config into a single atomic operation, or add epoch-specific validation.

---

### P2-L-01: No Quorum — Single Voter Dictates Parameters

**Severity**: LOW
**Contract**: KaskadGovernor.sol lines 175-193

No minimum participation threshold. A single voter — regardless of weight magnitude — can set any decision within [min, max]. Mitigated by narrow bounds (e.g., DAO_BURN_SHARE_BPS range is only 5%).

---

### P2-L-02: Missed Epoch Finalization Is Permanent

**Severity**: LOW
**Contract**: KaskadGovernor.sol line 161

`finalizeEpoch` enforces `epoch == currentEpoch() - 1`. If epoch N is not finalized before epoch N+2 starts (23-day window), it is permanently lost. Combined with P2-H-01, a blocked hook can cause permanent epoch loss.

---

### P2-L-03: `emissionManager` Can Be Set to Non-Contract Address

**Severity**: LOW
**Contract**: KaskadGovernor.sol lines 211-216

No code-existence check. Combined with the missing try/catch (P2-H-01), setting to an EOA bricks finalization.

---

### P2-L-04: Emission Split Computation Is Dead Code

**Severity**: LOW
**Contract**: EmissionManager.sol lines 104-113

`_distributeEpochEmission` computes supplier/borrower split but only emits it in an event. `configureAssets` assigns the same `emissionPerSecond` to all assets with no split. The event misleads off-chain systems.

---

### P2-L-05: `emissionSplitBps > 10000` Causes Revert

**Severity**: LOW
**Contract**: EmissionManager.sol lines 108-110

`borrowerAmount = totalEmission - supplierAmount` underflows if `splitBps > 10000`. Currently mitigated by governor bounds [4000, 6000], but no defense-in-depth.

---

### P2-L-06: Double Division Truncation in `emissionPerSecond`

**Severity**: LOW
**Contract**: EmissionManager.sol lines 77-79

`epochEmission / DURATION / assets.length` — two sequential divisions compound truncation. Max loss ~10.4M wei per epoch (4 assets). Unrecoverable tokens accumulate in RewardsController.

---

### P2-L-07: Vault Has No Admin Role — Permanently Frozen Access Control

**Severity**: LOW
**Contract**: KSKDEmissionVault.sol lines 43-62

No `DEFAULT_ADMIN_ROLE` granted. If EmissionManager is compromised, the vault's emission manager cannot be changed. Likely by design (immutability guarantee), but eliminates all recovery paths.

---

### P2-L-08: Strategy Initial Values Diverge From DecisionParams BASE

**Severity**: LOW
**Contract**: KaskadStrategy.sol lines 107-116

| Parameter | DecisionParams BASE | Strategy Initial | Delta |
|-----------|-------------------|-----------------|-------|
| `borrowerUptimeThresholdBps` | 5000 (50%) | 5500 (55%) | Uses MAX |
| `emissionSplitBps` | 4000 (40%) | 5000 (50%) | Midrange |

Protocol operates with non-default parameters before first governance finalization.

---

### P2-L-09: Dead Code With Divergent Bounds in KaskadStrategy

**Severity**: LOW
**Contract**: KaskadStrategy.sol lines 118-129

8 `private constant` bounds declared but never used. Two diverge from DecisionParams:
- `SUPPLIER_UPTIME_MIN_BPS`: 8000 (strategy) vs 8750 (DecisionParams)
- `BORROWER_UPTIME_MAX_BPS`: 6000 (strategy) vs 5500 (DecisionParams)

---

### P2-L-10: Hardcoded Loop Bound `10` — Enum Fragility

**Severity**: LOW
**Contract**: KaskadGovernor.sol lines 87, 106, 175

Loop `for (uint8 i = 1; i <= 10; ++i)` and vote validation against `Decision.MILESTONE_TVL_VS_VESTED_SHARE_BPS`. Adding a new enum member requires updates in 3+ locations.

---

### P2-I-01: CEI Ordering in `finalizeEpoch`

`epochFinalized[epoch] = true` set after external calls to `strategy.applyDecision()`. Mitigated by `nonReentrant`.

### P2-I-02: Default to `minBps` on Zero Participation

Design choice — may not match intent for all parameters (e.g., emission split defaults to 40% suppliers, the minimum).

### P2-I-03: `configureAssets` Distribution End Extends Beyond Epoch 34

`end(current() + 12)` can exceed `end(35)`. RewardsController continues distributing past the emission schedule.

### P2-I-04: Epoch Start Synchronization Depends on Deployment Discipline

`EmissionManager` and `KSKDEmissionVault` have independent `epochStartTimestamp` constructors. Mismatched values cause epoch desync.

### P2-I-05: Missing BASE Constants for 5 Parameters

Only MIN/MAX defined for: `UNDISTRIBUTED_TO_NEXT_EPOCH_BPS`, `DAO_TVL_INCENTIVES_SHARE_BPS`, `DAO_BURN_SHARE_BPS`, `DAO_KASPA_CORE_SHARE_BPS`, `MILESTONE_TVL_VS_VESTED_SHARE_BPS`.

### P2-I-06: Rounding Dust Locked in Vault

Emission schedule sums to 100% algebraically, but Solidity integer division locks ~5360 wei max. No sweep function exists.

---

## Positive Observations

1. **Robust double-vote prevention**: `hasVoted[epoch][msg.sender][decision]` per-epoch, per-user, per-decision — cannot be bypassed
2. **Re-finalization impossible**: `epochFinalized` flag + `nonReentrant` = airtight
3. **Bounded decisions mathematically guaranteed**: Weighted average of values in [min, max] must produce result in [min, max]. Integer truncation only rounds down, still ≥ min
4. **Sound emission schedule**: Algebraic fractions sum to exactly 100% over 35 epochs. `emittedTotal` guard prevents over-emission. `epochClaimed` CEI pattern is correct
5. **Immutable strategy reference**: Governor's `strategy` is immutable — no post-deploy substitution
6. **Permissionless finalization**: No liveness dependency on a privileged actor
7. **uint32 packing verified correct**: All 10 decision ranges pack/unpack symmetrically, no bit alignment issues
8. **Overflow safety**: Solidity 0.8+ protects `sumWeightedValues` accumulation

---

## Cross-References to Phase 1

- **P1-H-01** (TVL component dead during voting) directly impacts P2-M-01 (flash loan becomes exploitable once fixed)
- **P2-L-08** (divergent strategy defaults) relates to P1-M-08 (no bounds validation in `applyDecision`)

---

*Phase 2 complete. Proceed to Phase 3 (Vesting & Growth).*
