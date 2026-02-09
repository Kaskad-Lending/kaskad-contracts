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

## Audit Scope

19 contracts — **4 461 LOC** (3 308 nSLOC)

| Contract | LOC | nSLOC | Description |
|----------|----:|------:|-------------|
| **Token & Vesting** | | | |
| `src/KSKD.sol` | 26 | 21 | ERC-20 governance token |
| `src/vesting/TeamVesting.sol` | 217 | 141 | Team token vesting with cliff |
| `src/vesting/CommunityRoundVesting.sol` | 316 | 211 | Community round vesting |
| **DAO & Governance** | | | |
| `src/dao/KaskadGovernor.sol` | 238 | 179 | Epoch-based governance |
| `src/dao/KaskadStrategy.sol` | 645 | 515 | Voting weight & eligibility |
| `src/dao/KaskadActivityTracker.sol` | 683 | 480 | User activity tracking & reward finalization |
| `src/dao/EmissionManager.sol` | 142 | 110 | KSKD emission distribution |
| `src/dao/KSKDEmissionVault.sol` | 116 | 79 | Emission token storage |
| **Rewards** | | | |
| `src/KaskadRewardsController.sol` | 637 | 507 | Extended Aave rewards with lazy calculation |
| `src/pools/StKSKDVault.sol` | 141 | 97 | Staked KSKD vault |
| `src/pools/GrowthPool.sol` | 269 | 185 | Growth incentive pool |
| **Revenue & Buyback** | | | |
| `src/revenue-splitter/DaoRevenueSplitter.sol` | 206 | 164 | Protocol revenue distribution |
| `src/revenue-splitter/BasketRevenueSplitter.sol` | 109 | 94 | Basket revenue distribution |
| `src/utils/SupplyAdjustment.sol` | 175 | 119 | Buyback & burn mechanism |
| `src/utils/Basket4626.sol` | 251 | 199 | Multi-token vault for DAO treasury |
| `src/utils/DecisionParams.sol` | 130 | 94 | Governance decision parameter library |
| **Interfaces** | | | |
| `src/interfaces/IKaskadStrategy.sol` | 87 | 59 | Strategy interface |
| `src/interfaces/IKaskadActivityTracker.sol` | 43 | 32 | Activity tracker interface |
| `src/interfaces/IEmissionManager.sol` | 30 | 22 | Emission manager interface |

### Out of Scope

- `lib/aave-v3-origin` — Aave V3 core (already audited)
- `src/mocks/` — Test mock contracts
- `src/config/` — Market configuration
- `src/deploy/` — Deployment scripts
- `script/` — Foundry deploy scripts
- `test/` — Test suite

## Dependencies

- [Aave V3.3](https://github.com/aave-dao/aave-v3-origin) - Core lending protocol
- [Uniswap V2](https://github.com/Uniswap/v2-core) - DEX for buyback
- [OpenZeppelin](https://github.com/OpenZeppelin/openzeppelin-contracts) - Security primitives
- [Forge Std](https://github.com/foundry-rs/forge-std) - Testing framework

## Build & Test

```bash
forge install
forge build
forge test
forge test -vvv
```

## License

MIT
