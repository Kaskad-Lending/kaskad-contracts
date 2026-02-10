# Phase 4 Audit Report — Revenue & Utility

**Contracts**: DaoRevenueSplitter, BasketRevenueSplitter, SupplyAdjustment, Basket4626, KSKD
**nSLOC**: 597 (18% of audit scope)
**Date**: 2026-02-10

---

## Executive Summary

Phase 4 covers the revenue distribution pipeline and the KSKD token itself. We identified **0 High**, **4 Medium**, **7 Low**, and **5 Informational** findings.

No critical issues. The most impactful finding: **DaoRevenueSplitter stores local BPS parameters that are never used** — `split()` exclusively reads governance parameters from the Strategy, making the admin setter functions dead code that creates a dangerous false sense of control.

---

## Findings Summary

| ID | Severity | Contract | Title |
|----|----------|----------|-------|
| P4-M-01 | **MEDIUM** | DaoRevenueSplitter | Local BPS state is dead code — `split()` exclusively uses Strategy params |
| P4-M-02 | **MEDIUM** | BasketRevenueSplitter | Single non-whitelisted token bricks entire `splitRevenue` |
| P4-M-03 | **MEDIUM** | DaoRevenueSplitter | `initialize()` lacks access control — front-running risk |
| P4-M-04 | **MEDIUM** | SupplyAdjustment | `initialize()` lacks access control — front-running risk |
| P4-L-01 | LOW | BasketRevenueSplitter | `uint8` loop counter limits to 255 tokens per call |
| P4-L-02 | LOW | Basket4626 | `totalAssets()` uses unchecked arithmetic |
| P4-L-03 | LOW | Basket4626 | Tokens with 0 decimals silently excluded |
| P4-L-04 | LOW | KSKD | No zero-address checks in constructor |
| P4-L-05 | LOW | DaoRevenueSplitter | Treasury silently absorbs slack when totalBps < 10000 |
| P4-L-06 | LOW | SupplyAdjustment | `Ownable(msg.sender)` creates temporary unintended owner |
| P4-L-07 | LOW | BasketRevenueSplitter | No zero-address checks on constructor parameters |
| P4-I-01 | INFO | Basket4626 | `tokens` array grows monotonically — disabled tokens not removed |
| P4-I-02 | INFO | Basket4626 | Deposit/redeem share asymmetry is by design (inflation protection) |
| P4-I-03 | INFO | DaoRevenueSplitter | Inherits DecisionParams only for dead setter bounds validation |
| P4-I-04 | INFO | SupplyAdjustment | `redeemBasketShares` is fully permissionless |
| P4-I-05 | INFO | KSKD | No mint function post-deploy — immutable supply |

---

## Detailed Findings

### P4-M-01: DaoRevenueSplitter Local BPS State Is Dead Code

**Severity**: MEDIUM
**Contract**: DaoRevenueSplitter.sol, lines 48-49 vs 156-158

**Description**: The contract stores two local BPS parameters with admin setter functions:

```solidity
// State (lines 48-49)
uint16 public cashflowToVotersBps;
uint16 public coreFundingBps;

// Setters (lines 103-113)
function setCashflowToVotersBps(uint16 bps) external onlyRole(DEFAULT_ADMIN_ROLE) { ... }
function setCoreFundingBps(uint16 bps) external onlyRole(DEFAULT_ADMIN_ROLE) { ... }
```

However, `split()` ignores these entirely and reads from the Strategy contract:

```solidity
// split() reads exclusively from strategy (lines 156-158)
uint16 votersBps = strategy.cashflowToVotersBpsGov();
uint16 buybackBps = strategy.supplyAdjustmentShareBpsGov();
uint16 coreBps = strategy.coreFundingShareBpsGov();
```

The local state variables are never read by any state-changing function. The admin setter functions with bounds validation from DecisionParams give a false sense of control — calling `setCashflowToVotersBps(7000)` has zero effect on actual revenue distribution.

**Impact**: Admin believes they can override governance parameters in an emergency. In reality, only governance (via `KaskadStrategy.applyDecision`) controls the split. There is no admin escape hatch for revenue distribution.

**Recommendation**: Either (a) remove the dead state variables and setters, or (b) implement a dual-source pattern where admin values serve as overrides when set, falling back to strategy values.

---

### P4-M-02: Single Non-Whitelisted Token Bricks Entire `splitRevenue`

**Severity**: MEDIUM
**Contract**: BasketRevenueSplitter.sol, lines 70-105

**Description**: `splitRevenue` has a two-pass architecture:
1. **Pass 1** (line 46-64): Count tokens with non-zero Recipient A share
2. **Pass 2** (line 70-105): Transfer Recipient B shares + deposit Recipient A shares into Basket

In pass 2, for each token with balance:
- Recipient B's share is transferred via `safeTransfer` (line 99)
- Recipient A's share is accumulated for batch `depositBasket` (line 104)

If **any** token in the accumulated deposit list is not whitelisted in Basket4626 (i.e., `decimals[t] == 0`), the `depositBasket` call reverts with `NotAllowed`, rolling back the **entire transaction** — including Recipient B's transfers.

**Attack scenario**:
1. Basket admin disables a token via `allowToken(token, false)`
2. That token still has balance in the BasketRevenueSplitter
3. A caller includes that token in the `splitRevenue` array
4. Entire transaction reverts — no one receives anything
5. Even passing only whitelisted tokens doesn't help if the disabled token was part of a previous batch attempt

**Impact**: A single token being disabled in the Basket can permanently block revenue splitting for all tokens until the disabled token's balance is somehow removed. Since BasketRevenueSplitter has no sweep function, the balance is stuck.

**Recommendation**: Skip non-whitelisted tokens in pass 2 (send their full balance to Recipient B instead), or add a sweep function for stranded tokens.

---

### P4-M-03: DaoRevenueSplitter `initialize()` Lacks Access Control

**Severity**: MEDIUM
**Contract**: DaoRevenueSplitter.sol, lines 80-83

**Description**: Same pattern as P1-M-07, P2-M-04, P3-M-05:

```solidity
function initialize(address strategy_) external initializer {
    if (strategy_ == address(0)) revert ZeroAddress();
    strategy = IKaskadStrategy(strategy_);
}
```

No role check. Between deployment and initialization, anyone can front-run and set a malicious strategy contract. Since `split()` reads all BPS parameters from the strategy, a malicious strategy could return:
- `cashflowToVotersBpsGov() = 10000` → 100% to attacker-controlled receiver
- All others = 0 → treasury, buyback, core get nothing

**Impact**: The attacker doesn't directly steal funds (they'd need to call `split` with `receiver` being their address), but they permanently corrupt the strategy reference. The `initializer` flag is burned, preventing legitimate configuration.

**Mitigation**: Admin can work around by having DEFAULT_ADMIN_ROLE, but there's no setter for `strategy` after initialization.

**Recommendation**: Add `onlyRole(DEFAULT_ADMIN_ROLE)` to `initialize()`, and add a `setStrategy()` admin function for recovery.

---

### P4-M-04: SupplyAdjustment `initialize()` Lacks Access Control

**Severity**: MEDIUM
**Contract**: SupplyAdjustment.sol, lines 56-73

**Description**: Same pattern. No `onlyOwner` check:

```solidity
function initialize(
    KSKD kskd_, IAaveOracle oracle_, Basket4626 basket_, address admin_
) external initializer {
    ...
    KSKD_TOKEN = kskd_;
    ORACLE = oracle_;
    BASKET = basket_;
    _transferOwnership(admin_);
}
```

An attacker can front-run and set:
- `ORACLE` to a malicious oracle returning fake prices → keepers burn KSKD at wrong rates
- `admin_` to themselves → full owner control (pause, slippage changes)
- `KSKD_TOKEN` to a token they control → burn mechanism broken

**Impact**: Complete takeover of the buyback-and-burn mechanism. The constructor sets deployer as initial owner via `Ownable(msg.sender)`, but `_transferOwnership(admin_)` in `initialize` overrides it.

**Recommendation**: Add `onlyOwner` to `initialize()`, or use atomic deploy+init.

---

### P4-L-01: `uint8` Loop Counter Limits to 255 Tokens

**Severity**: LOW
**Contract**: BasketRevenueSplitter.sol, lines 46, 70

```solidity
for (uint8 x; x < tokens.length; ++x) {
```

`uint8` overflows at 256 in Solidity 0.8+ (checked arithmetic → revert). If `tokens.length > 255`, the function reverts at the 256th iteration. Practically unlikely (revenue splitting rarely involves 255+ tokens), but the limit is artificial.

**Recommendation**: Use `uint256` for the loop counter.

---

### P4-L-02: Basket4626 `totalAssets()` Uses Unchecked Arithmetic

**Severity**: LOW
**Contract**: Basket4626.sol, lines 104-106

```solidity
unchecked {
    v += (q * prices[i]) / (10 ** d);
}
```

If `q * prices[i]` overflows `uint256`, the result silently wraps. For standard tokens (supply < 1e30, price < 1e15), this is safe. But a malicious token with `balanceOf` returning `type(uint256).max` could cause silent overflow, corrupting `totalAssets()` and all share price calculations.

**Impact**: Theoretical — requires a malicious token to be whitelisted in the basket. Admin-gated via `allowToken`.

**Recommendation**: Remove `unchecked` or add an overflow check.

---

### P4-L-03: Tokens With 0 Decimals Silently Excluded

**Severity**: LOW
**Contract**: Basket4626.sol, lines 54-58, 97-98

`decimals[t] == 0` serves double duty as both "not allowed" sentinel and actual decimal value. Tokens with `decimals() == 0` (while rare, they exist) can never be used in Basket4626 — they're perpetually treated as disabled.

**Recommendation**: Use a separate `allowed` mapping, or store `decimals + 1` to distinguish 0-decimal tokens from disabled tokens.

---

### P4-L-04: KSKD Constructor Has No Zero-Address Checks

**Severity**: LOW
**Contract**: KSKD.sol, lines 9-21

None of the four recipient addresses are validated:

```solidity
constructor(..., address emissionVault, address communityTreasury,
            address teamVesting, address ecosystemTreasury) {
    _mint(emissionVault, ...);   // Could be address(0) → effectively burned
    _mint(communityTreasury, ...);
    _mint(teamVesting, ...);
    _mint(ecosystemTreasury, ...);
}
```

If any address is `address(0)`, the corresponding allocation is minted to the zero address — permanently lost. OpenZeppelin's ERC20 `_mint` does not revert for `address(0)` in all versions.

**Note**: OZ v5's `_update` does check `to != address(0)` for mints, so this would actually revert. Severity depends on the exact OZ version used.

---

### P4-L-05: Treasury Silently Absorbs Slack When totalBps < 10000

**Severity**: LOW
**Contract**: DaoRevenueSplitter.sol, lines 160-166

When governance parameters sum to less than 10000 BPS:

```solidity
uint256 divisor = totalBps > 10_000 ? totalBps : 10_000;
// ...
uint256 toTreasury = basketShares - toVoters - toBuyback - toCore;
```

With minimum governance values: `5000 + 1500 + 500 = 7000`. Treasury receives the remaining 30% as a silent bonus. This is likely intentional (treasury is the residual receiver), but is never documented or validated.

**Impact**: At minimum governance values, treasury receives ~30% of all revenue with no explicit voter approval. Maximum governance values (10750 BPS) squeeze treasury to near-zero via normalization.

---

### P4-L-06: SupplyAdjustment Temporary Owner Before Initialize

**Severity**: LOW
**Contract**: SupplyAdjustment.sol, line 53

```solidity
constructor() Ownable(msg.sender) {}
```

The deployer becomes the temporary owner. Between deployment and `initialize()`, the deployer can call `setSlippage()`, `pause()`, `transferOwnership()`. If a multi-step deployment script deploys then initializes in separate transactions, there's a window where the deployer (or a front-runner using P4-M-04) has full owner access.

---

### P4-L-07: BasketRevenueSplitter No Zero-Address Checks

**Severity**: LOW
**Contract**: BasketRevenueSplitter.sol, lines 24-42

Constructor accepts `basket_`, `recipientB`, `receiver`, and `weth_` without zero-address validation. If any is `address(0)`:
- `basket_ = 0` → `depositBasket` calls fail
- `recipientB = 0` → tokens sent to zero address (burned)
- `receiver = 0` → basket shares minted to zero address
- `weth_ = 0` → ETH wrapping reverts

All are immutable — no recovery path.

---

### P4-I-01: Basket4626 `tokens` Array Grows Monotonically

**Contract**: Basket4626.sol

`allowToken(t, false)` sets `decimals[t] = 0` but does not remove `t` from the `tokens` array. The array only grows. `totalAssets()` and `redeemProRata` skip disabled tokens (check `decimals[t] == 0`), but the iteration cost increases with each token ever added.

### P4-I-02: Deposit/Redeem Share Asymmetry by Design

**Contract**: Basket4626.sol, lines 183-188 vs 199-201

Deposits use virtual shares/assets: `shares = (assets * (totalSupply + 1000)) / (totalAssets + 1)`.
Redemptions use actual totalSupply: `out = (balance * shares) / totalSupply()`.

This asymmetry is the standard ERC4626 inflation attack protection. The virtual offset (`_virtualShares() = 1000`, `_virtualAssets() = 1`) makes the first deposit slightly unfavorable, preventing the classic front-running attack where an attacker inflates share price via direct token donation.

### P4-I-03: DaoRevenueSplitter Inherits DecisionParams Unnecessarily

**Contract**: DaoRevenueSplitter.sol

The `DecisionParams` inheritance provides bounds constants used only in `_setCashflowToVotersBps` and `_setCoreFundingBps`. Since these setters control dead state (P4-M-01), the inheritance serves no functional purpose.

### P4-I-04: `redeemBasketShares` Is Permissionless

**Contract**: SupplyAdjustment.sol, lines 87-102

Anyone can call `redeemBasketShares()` to convert the contract's Basket shares into underlying tokens. Not exploitable — the tokens remain in the contract — but allows timing attacks where an adversary redeems shares when underlying token prices are at a specific ratio.

### P4-I-05: KSKD Has No Mint Function Post-Deploy

**Contract**: KSKD.sol

The entire 1B KSKD supply is minted in the constructor. No `mint` function exists. This is an immutability guarantee — no inflation possible. The only supply change is via `burn()`, which is permissionless (caller burns their own tokens only).

---

## Positive Observations

### DaoRevenueSplitter
- **Dynamic divisor prevents revert on >100% BPS sum** — `totalBps > 10000 ? totalBps : 10000` is a robust normalization pattern that silently handles governance parameter overflow
- **Treasury as residual receiver** — `toTreasury = basketShares - toVoters - toBuyback - toCore` ensures zero value leakage — every wei is accounted for
- **Proper `nonReentrant` + `whenNotPaused` on `split()`** — Defense-in-depth on the only state-changing public function
- **Zero-address validation** — All setter functions and constructor validate non-zero addresses

### BasketRevenueSplitter
- **Fully permissionless design** — No admin roles, no privileged functions. Reduces liveness risk
- **Correct ETH wrapping** — Native ETH is wrapped to WKAS before processing, enabling uniform ERC20 handling
- **Fee-on-transfer tokens handled correctly** — Recipient B gets `balance - amount_A`, not a calculated BPS, preventing rounding issues with exotic tokens
- **`nonReentrant` protection** — Guards against reentrancy via ERC777/callback tokens

### Basket4626
- **Inflation attack protected** — Virtual shares (1000) + virtual assets (1) offset makes front-running first deposit unprofitable
- **Fee-on-transfer tokens explicitly rejected** — `if (got != a) revert BadToken()` in `_depositBasket`
- **Pre-transfer `totalAssets` snapshot** — `vBefore = totalAssets()` captured before transfers prevents manipulation within the deposit
- **Proper CEI in `redeemProRata`** — `_burn` before `safeTransfer` loop, with `nonReentrant`
- **Disabled tokens correctly skipped** — Both `totalAssets()` and `redeemProRata` check `decimals[t] == 0`

### SupplyAdjustment
- **Correct decimal normalization** — `(assetAmount * assetPrice * 1e18) / (kskdPrice * 10^assetDecimals)` handles 6-decimal and 18-decimal assets correctly
- **Oracle sentinel integration** — Blocks operations during L2 sequencer downtime, preventing stale price exploitation
- **Slippage bounds enforced** — [1%, 5%] range prevents admin from setting exploitative keeper discounts
- **Keeper model is sound** — Keeper provides KSKD (which is burned), receives assets. No direct mint — keeper must acquire KSKD on the open market, creating natural buy pressure

### KSKD
- **Allocations sum to exactly 100%** — `(39/100) + (2326/10000) + (125/1000) + (2524/10000) = 1.0` with zero rounding dust at 1B * 1e18 precision
- **Minimal attack surface** — No admin, no mint, no upgrade, no hooks. Just ERC20 + burn
- **Burn is permissionless and self-only** — `_burn(msg.sender, amount)` — no one can burn another user's tokens
- **Immutable supply cap** — Constructor-only minting. Strongest possible supply guarantee

---

## Cross-References to Previous Phases

- **P4-M-01** (dead local BPS state) relates to **P2-M-03** (DAO split params can exceed 100%) — the DaoRevenueSplitter handles the overflow defensively with the dynamic divisor, but the local state that was supposed to provide admin override is inert
- **P4-M-03/P4-M-04** (initialize front-running) are the 5th and 6th instances of this pattern across the protocol: **P1-M-07**, **P2-M-04**, **P3-M-05**, now P4-M-03 and P4-M-04. This is a systemic deployment risk
- **P4-M-02** (disabled token bricks splitRevenue) connects to Basket4626's `allowToken` mechanism — admin actions on the basket have unintended side effects on the revenue splitter
- **P4-I-04** (permissionless `redeemBasketShares`) connects to the DaoRevenueSplitter → SupplyAdjustment flow: basket shares arrive from DaoRevenueSplitter, then anyone can trigger redemption to underlying tokens

---

## Test Coverage Assessment

| Contract | Tests | Coverage Quality |
|----------|-------|-----------------|
| DaoRevenueSplitter | 13 | Strong — covers split mechanics, bounds, overflow normalization, pause. Missing: dead local state verification, strategy=0 edge case |
| BasketRevenueSplitter | 3 | Light — covers basic split, zero balance, unknown token. Missing: ETH wrapping, >255 tokens, disabled basket token |
| SupplyAdjustment | 17 | Excellent — covers adjustment, partial amounts, oracle failures, sentinel, ownership. Missing: different decimal assets in same call |
| Basket4626 | 8 | Good — covers deposits, redemptions, disabled tokens, zero price. Missing: inflation attack PoC, large token count, overflow edge cases |
| KSKD | 2 | Minimal — covers allocation and burn only. Missing: zero-address constructor, transfer mechanics |

---

*Phase 4 complete. Proceed to Phase 5 (Cross-Cutting Concerns).*
