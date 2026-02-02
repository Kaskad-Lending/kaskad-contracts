# Kaskad Protocol - Security Audit Specifications

**Version:** 1.0
**Date:** 2026-02-02
**Protocole:** Kaskad Lending Protocol
**Base:** Aave V3.3
**Blockchain cible:** EVM-compatible

---

## Table des Matières

1. [Objectifs de l'Audit](#1-objectifs-de-laudit)
2. [Périmètre (Scope)](#2-périmètre-scope)
3. [Exclusions](#3-exclusions)
4. [Classification des Sévérités](#4-classification-des-sévérités)
5. [Méthodologie](#5-méthodologie)
6. [Outils et Configuration](#6-outils-et-configuration)
7. [Checklists de Sécurité](#7-checklists-de-sécurité)
8. [Invariants et Propriétés](#8-invariants-et-propriétés)
9. [Scénarios d'Attaque](#9-scénarios-dattaque)
10. [Analyse Économique](#10-analyse-économique)
11. [Livrables](#11-livrables)
12. [Critères d'Acceptation](#12-critères-dacceptation)

---

## 1. Objectifs de l'Audit

### 1.1 Objectifs Primaires

| ID | Objectif | Description |
|----|----------|-------------|
| O-01 | Identifier les vulnérabilités | Détecter toutes les failles de sécurité exploitables |
| O-02 | Évaluer la conformité Aave | Vérifier la compatibilité avec Aave V3.3 |
| O-03 | Valider la gouvernance | S'assurer que le système DAO est résistant aux attaques |
| O-04 | Auditer les mécanismes économiques | Vérifier la robustesse du tokenomics |
| O-05 | Tester les intégrations | Valider les interactions Uniswap, Chainlink, Aave |

### 1.2 Objectifs Secondaires

| ID | Objectif | Description |
|----|----------|-------------|
| O-06 | Optimisation gas | Identifier les inefficiences de gas |
| O-07 | Qualité du code | Évaluer la maintenabilité et lisibilité |
| O-08 | Couverture de tests | Mesurer et améliorer la couverture |
| O-09 | Documentation | Vérifier l'alignement code/documentation |

### 1.3 Questions de Sécurité Clés

```
Q1: Un attaquant peut-il voler des fonds du protocole ?
Q2: Un attaquant peut-il manipuler les rewards en sa faveur ?
Q3: Un attaquant peut-il prendre le contrôle de la gouvernance ?
Q4: Un attaquant peut-il bloquer le fonctionnement du protocole ?
Q5: Un attaquant peut-il exploiter les mécanismes de buyback ?
Q6: Les fonds des utilisateurs sont-ils protégés contre les admins malveillants ?
Q7: Le protocole est-il résistant aux flash loans ?
Q8: Les oracles peuvent-ils être manipulés ?
```

---

## 2. Périmètre (Scope)

### 2.1 Contrats In-Scope

#### Tier 1 - Critique (Revue approfondie + Fuzzing + PoC)

| Fichier | Lignes | Complexité | Justification |
|---------|--------|------------|---------------|
| `src/KSKD.sol` | ~50 | Faible | Token principal, supply fixe |
| `src/KaskadRewardsController.sol` | ~526 | Élevée | Distribution rewards, calculs critiques |
| `src/utils/SupplyAdjustment.sol` | ~320 | Élevée | Buyback Uniswap, manipulation MEV |
| `src/dao/KaskadGovernor.sol` | ~178 | Moyenne | Voting, flash loan attacks |
| `src/dao/EmissionManager.sol` | ~150 | Moyenne | Contrôle des émissions |

#### Tier 2 - Élevé (Revue approfondie + Tests ciblés)

| Fichier | Lignes | Complexité | Justification |
|---------|--------|------------|---------------|
| `src/dao/KaskadActivityTracker.sol` | ~509 | Élevée | Calculs lazy, reward distribution |
| `src/dao/KaskadStrategy.sol` | ~563 | Élevée | Voting weight, oracle usage |
| `src/dao/KSKDEmissionVault.sol` | ~100 | Moyenne | Vault des émissions |
| `src/pools/GrowthPool.sol` | ~195 | Moyenne | Approvals, milestones |
| `src/pools/StKSKDVault.sol` | ~130 | Moyenne | Staking, voting power |
| `src/utils/Basket4626.sol` | ~239 | Moyenne | Multi-token vault |

#### Tier 3 - Moyen (Revue standard)

| Fichier | Lignes | Complexité | Justification |
|---------|--------|------------|---------------|
| `src/vesting/TeamVesting.sol` | ~150 | Faible | Vesting linéaire |
| `src/vesting/CommunityRoundVesting.sol` | ~200 | Moyenne | Multi-round vesting |
| `src/revenue-splitter/DaoRevenueSplitter.sol` | ~150 | Moyenne | Revenue distribution |
| `src/config/kaskad/EpochConfig.sol` | ~50 | Faible | Configuration epochs |
| `src/utils/DecisionParams.sol` | ~100 | Faible | Paramètres governance |

#### Tier 4 - Faible (Revue légère)

| Fichier | Lignes | Complexité | Justification |
|---------|--------|------------|---------------|
| `src/MarketInput.sol` | ~50 | Faible | Interface Aave |
| `src/interfaces/*.sol` | ~300 | Faible | Interfaces uniquement |
| `src/config/*.sol` | ~100 | Faible | Configuration |

### 2.2 Scripts de Déploiement In-Scope

| Fichier | Priorité | Vérification |
|---------|----------|--------------|
| `script/DeployKaskadTokenomics.s.sol` | Haute | Paramètres initiaux, permissions |
| `script/DeployKaskadAaveV3.s.sol` | Haute | Configuration Aave |
| `src/deploy/OneTimeDeployer.sol` | Haute | Séquence de déploiement |

### 2.3 Dépendances à Auditer

| Dépendance | Version | Action |
|------------|---------|--------|
| OpenZeppelin Contracts | À vérifier | Vérifier CVEs connues |
| Aave V3 Core | 3.3.x | Checklist fork Aave |
| Uniswap V2 Periphery | 1.1.x | Vérifier intégration |
| Chainlink Aggregator | À vérifier | Vérifier staleness checks |

---

## 3. Exclusions

### 3.1 Hors Scope

| Élément | Raison |
|---------|--------|
| `src/mocks/*.sol` | Contrats de test uniquement |
| Tests Foundry (`test/`) | Non déployés en production |
| Frontend/Backend | Audit smart contracts uniquement |
| Infrastructure off-chain | Hors périmètre |
| Audits de l'Aave V3 core | Déjà audité par Aave |

### 3.2 Hypothèses

```
H1: La blockchain sous-jacente fonctionne correctement
H2: Les oracles Chainlink retournent des prix corrects (sauf manipulation)
H3: Les clés privées des admins ne sont pas compromises (sauf analyse centralisation)
H4: Le compilateur Solidity 0.8.24 n'a pas de bugs critiques
H5: Les contrats Aave V3.3 core sont sécurisés
```

---

## 4. Classification des Sévérités

### 4.1 Définitions

| Sévérité | Impact | Probabilité | Action Requise |
|----------|--------|-------------|----------------|
| **CRITICAL** | Perte de fonds directe | Élevée | Blocker - Correction immédiate |
| **HIGH** | Perte de fonds conditionnelle ou DoS permanent | Moyenne-Élevée | Correction avant déploiement |
| **MEDIUM** | Perte limitée ou DoS temporaire | Moyenne | Correction recommandée |
| **LOW** | Impact minimal, edge cases | Faible | À considérer |
| **INFORMATIONAL** | Best practices, gas | N/A | Suggestion |

### 4.2 Matrice Impact/Probabilité

```
                    PROBABILITÉ
                    Faible    Moyenne    Élevée
              ┌─────────────────────────────────┐
    Élevé     │  MEDIUM  │   HIGH   │ CRITICAL │
IMPACT Moyen  │   LOW    │  MEDIUM  │   HIGH   │
    Faible    │   INFO   │   LOW    │  MEDIUM  │
              └─────────────────────────────────┘
```

### 4.3 Critères d'Impact

| Niveau | Critères |
|--------|----------|
| **Élevé** | Perte > $100K, compromise totale du protocole, données sensibles exposées |
| **Moyen** | Perte $10K-$100K, fonctionnalité majeure impactée, manipulation partielle |
| **Faible** | Perte < $10K, inconvénience utilisateur, edge case rare |

---

## 5. Méthodologie

### 5.1 Vue d'Ensemble du Processus

```
┌─────────────────────────────────────────────────────────────────┐
│                    AUDIT WORKFLOW                                │
├─────────────────────────────────────────────────────────────────┤
│                                                                  │
│  ┌──────────┐    ┌──────────┐    ┌──────────┐    ┌──────────┐  │
│  │ Phase 1  │───▶│ Phase 2  │───▶│ Phase 3  │───▶│ Phase 4  │  │
│  │ Recon    │    │ Static   │    │ Manual   │    │ Dynamic  │  │
│  └──────────┘    └──────────┘    └──────────┘    └──────────┘  │
│       │               │               │               │         │
│       ▼               ▼               ▼               ▼         │
│  ┌──────────┐    ┌──────────┐    ┌──────────┐    ┌──────────┐  │
│  │ Phase 5  │◀───│ Phase 6  │◀───│ Phase 7  │◀───│ Phase 8  │  │
│  │ Report   │    │ Verify   │    │ Economic │    │ Formal   │  │
│  └──────────┘    └──────────┘    └──────────┘    └──────────┘  │
│                                                                  │
└─────────────────────────────────────────────────────────────────┘
```

### 5.2 Phase 1: Reconnaissance

**Objectif:** Comprendre l'architecture et identifier les surfaces d'attaque

| Tâche | Livrable |
|-------|----------|
| Mapper l'architecture | Diagramme de flux de données |
| Identifier les entry points | Liste des fonctions publiques/external |
| Documenter les rôles | Matrice des permissions |
| Analyser les dépendances | Graphe de dépendances |
| Identifier les assets | Liste des fonds à risque |

**Checklist Reconnaissance:**
```
[ ] Lire toute la documentation existante
[ ] Identifier tous les contrats déployables
[ ] Mapper les interactions entre contrats
[ ] Lister toutes les fonctions privilégiées
[ ] Identifier les sources de fonds (deposits, treasury, etc.)
[ ] Documenter les intégrations externes
[ ] Comprendre le flow des rewards
[ ] Comprendre le flow de gouvernance
```

### 5.3 Phase 2: Analyse Statique

**Objectif:** Détecter automatiquement les vulnérabilités connues

| Outil | Configuration | Cible |
|-------|---------------|-------|
| Slither | Default + custom detectors | Tous les contrats |
| Mythril | Max depth 50 | Contrats Tier 1-2 |
| Semgrep | Rules DeFi custom | Patterns spécifiques |

**Output attendu:**
```
- Rapport Slither JSON/Markdown
- Rapport Mythril avec traces
- Liste des findings triés par sévérité
- False positives documentés
```

### 5.4 Phase 3: Revue Manuelle

**Objectif:** Identifier les vulnérabilités logiques et contextuelles

**Approche par contrat:**
```
Pour chaque contrat:
1. Lire le code ligne par ligne
2. Annoter les sections critiques
3. Vérifier contre les checklists
4. Documenter les questions/concerns
5. Tracer les flux de données
6. Identifier les trust boundaries
```

**Focus Areas:**
| Area | Questions |
|------|-----------|
| Access Control | Qui peut appeler quoi ? Peut-on bypass ? |
| State Changes | Les états sont-ils cohérents ? Race conditions ? |
| External Calls | Reentrancy ? Return values vérifiés ? |
| Math | Overflow ? Rounding ? Precision loss ? |
| Oracle | Manipulation ? Staleness ? Fallback ? |
| Timing | Frontrunning ? Epoch boundaries ? |

### 5.5 Phase 4: Analyse Dynamique

**Objectif:** Valider les vulnérabilités avec des tests exécutables

| Type | Outil | Objectif |
|------|-------|----------|
| Unit Tests | Foundry | Couvrir les edge cases |
| Fuzz Tests | Foundry/Echidna | Trouver les inputs cassants |
| Invariant Tests | Foundry | Valider les propriétés |
| Integration Tests | Foundry | Tester les interactions |
| PoC Exploits | Foundry | Prouver les vulnérabilités |

### 5.6 Phase 5: Analyse Économique

**Objectif:** Évaluer la robustesse des incentives économiques

| Analyse | Méthode |
|---------|---------|
| Tokenomics | Simulation Monte Carlo |
| Governance | Game theory analysis |
| MEV | Sandwich attack simulation |
| Liquidation | Stress testing |

### 5.7 Phase 6: Vérification Formelle (Optionnelle)

**Objectif:** Prouver mathématiquement les propriétés critiques

| Outil | Usage |
|-------|-------|
| Certora | Prover CVL pour invariants |
| Halmos | Symbolic testing |
| HEVM | Symbolic execution |

### 5.8 Phase 7: Vérification des Corrections

**Objectif:** S'assurer que les fixes sont corrects

```
Pour chaque fix:
1. Vérifier que le fix adresse la cause racine
2. Vérifier qu'il n'introduit pas de régression
3. Re-exécuter les tests de la vulnérabilité
4. Vérifier les effets de bord
```

### 5.9 Phase 8: Rapport Final

**Objectif:** Documenter tous les findings et recommandations

---

## 6. Outils et Configuration

### 6.1 Analyse Statique

#### Slither

```bash
# Installation
pip install slither-analyzer

# Configuration slither.config.json
{
  "detectors_to_exclude": [],
  "exclude_informational": false,
  "exclude_low": false,
  "filter_paths": ["src/mocks", "test"],
  "solc_remaps": [
    "@openzeppelin=lib/openzeppelin-contracts",
    "@aave=lib/aave-v3-core"
  ]
}

# Commandes
slither . --json slither-report.json
slither . --print human-summary
slither . --print contract-summary
slither . --print function-summary
slither . --print call-graph
slither . --print inheritance-graph
```

#### Mythril

```bash
# Installation
pip install mythril

# Analyse
myth analyze src/utils/SupplyAdjustment.sol \
  --solc-json mythril-config.json \
  --max-depth 50 \
  --execution-timeout 3600

# Configuration mythril-config.json
{
  "remappings": [
    "@openzeppelin/=lib/openzeppelin-contracts/",
    "@aave/=lib/aave-v3-core/"
  ]
}
```

### 6.2 Fuzzing

#### Foundry Fuzz Tests

```toml
# foundry.toml additions
[fuzz]
runs = 10000
max_test_rejects = 100000
seed = '0x1234'
dictionary_weight = 40

[invariant]
runs = 1000
depth = 100
fail_on_revert = false
call_override = false
```

#### Echidna

```yaml
# echidna.yaml
testMode: assertion
testLimit: 100000
seqLen: 100
contractAddr: "0x1234..."
deployer: "0xdeployer..."
sender: ["0xuser1...", "0xuser2..."]
corpusDir: "echidna-corpus"
coverage: true
```

### 6.3 Environnement de Test

```bash
# Setup
forge install
forge build

# Tests existants
forge test -vvv

# Coverage
forge coverage --report lcov

# Gas report
forge test --gas-report
```

### 6.4 Outils Complémentaires

| Outil | Usage | Installation |
|-------|-------|--------------|
| `forge inspect` | ABI, storage layout | Inclus dans Foundry |
| `cast` | Interactions on-chain | Inclus dans Foundry |
| `solc-select` | Versions Solidity | `pip install solc-select` |
| `crytic-compile` | Compilation Slither | `pip install crytic-compile` |

---

## 7. Checklists de Sécurité

### 7.1 Checklist Générale Smart Contract

```
ACCESS CONTROL
[ ] Toutes les fonctions ont le bon modificateur de visibilité
[ ] Les fonctions admin sont protégées par des rôles
[ ] Les rôles ne peuvent pas être escaladés sans autorisation
[ ] Le transfert de ownership est en deux étapes
[ ] Les fonctions de pause sont accessibles en cas d'urgence
[ ] Pas de fonctions de self-destruct non protégées

REENTRANCY
[ ] Pattern Checks-Effects-Interactions respecté
[ ] Mutex/ReentrancyGuard sur les fonctions à risque
[ ] Pas d'appels externes avant les changements d'état
[ ] Les callbacks sont gérés de manière sécurisée

ARITHMETIC
[ ] Solidity 0.8+ utilisé (overflow natif) ou SafeMath
[ ] Pas de underflow possible dans les soustractions
[ ] Division par zéro impossible
[ ] Précision suffisante dans les calculs de pourcentage
[ ] Rounding direction appropriée (en faveur du protocole)

EXTERNAL CALLS
[ ] Return values vérifiés pour tous les appels externes
[ ] Pas de délégation à des contrats non vérifiés
[ ] Timeouts sur les appels externes si applicable
[ ] Fallback en cas d'échec d'appel externe

ORACLE
[ ] Prix ne peut pas être manipulé dans le même bloc
[ ] Vérification de staleness (updatedAt)
[ ] Vérification de prix aberrants (min/max bounds)
[ ] Source d'oracle décentralisée ou multi-source
[ ] Fallback oracle en cas de défaillance

INPUT VALIDATION
[ ] Tous les paramètres validés (non-zero, bounds)
[ ] Arrays: longueur vérifiée, pas de DoS par array géant
[ ] Addresses: vérification non-zero quand approprié
[ ] Slippage: paramètres de protection utilisateur

DATA HANDLING
[ ] Pas de storage collisions
[ ] Initializers protégés contre re-initialization
[ ] Pas de données sensibles stockées en clair
[ ] Events émis pour tous les changements d'état critiques

INTEGRATION
[ ] ERC20: approve race condition géré
[ ] ERC20: tokens avec fee-on-transfer gérés
[ ] ERC20: tokens rebasing gérés
[ ] ERC20: tokens avec blacklist gérés
[ ] Flash loans: pas d'exploitation possible
```

### 7.2 Checklist Spécifique Lending Protocol

```
COLLATERAL MANAGEMENT
[ ] Ratio de collatéral correctement calculé
[ ] Liquidation threshold approprié
[ ] Pas de manipulation du ratio via dépôt/retrait atomique
[ ] Collatéral ne peut pas être retiré si position à risque

LIQUIDATION
[ ] Liquidation incitative (profit pour liquidateurs)
[ ] Pas de liquidation injuste (manipulation prix)
[ ] Protection contre liquidations en cascade
[ ] Liquidation partielle possible
[ ] Grace period appropriée

INTEREST RATES
[ ] Modèle d'intérêt résistant aux manipulations
[ ] Pas de taux négatifs possibles
[ ] Utilization rate correctement calculé
[ ] Accrual frequency appropriée

BORROWING
[ ] Borrow limit correctement appliqué
[ ] Pas d'emprunt sans collatéral suffisant
[ ] Position de dette ne peut pas devenir négative
[ ] Repayment credité correctement
```

### 7.3 Checklist Spécifique Governance

```
VOTING MECHANISM
[ ] Snapshot au moment du vote (pas de double voting)
[ ] Voting power ne peut pas être inflaté
[ ] Flash loan ne peut pas affecter le vote
[ ] Délégation correctement implémentée
[ ] Quorum approprié

PROPOSALS
[ ] Timelock sur exécution des proposals
[ ] Proposals ne peuvent pas être exécutées deux fois
[ ] Cancel mechanism disponible
[ ] Paramètres de proposal bornés (min/max)

TOKENOMICS
[ ] Supply cap respecté
[ ] Inflation schedule correct
[ ] Vesting non bypassable
[ ] Emission rate ne peut pas être manipulé
```

### 7.4 Checklist Spécifique Aave Fork

```
AAVE V3 SPECIFICS
[ ] Flash loan premium correctement passé au receiver
[ ] E-mode oracle configurations vérifiées
[ ] Markets initialisés avec depositors (éviter manipulation)
[ ] Tokens non-standard (ERC667) gérés
[ ] Liquidation thresholds configurés correctement
[ ] Reserve factor approprié
[ ] Supply/borrow caps définis
[ ] Isolation mode configuré si nécessaire
[ ] Siloed borrowing vérifié
[ ] Risk admin séparé de pool admin
```

### 7.5 Checklist Intégration Uniswap

```
UNISWAP INTEGRATION
[ ] Slippage protection implémentée
[ ] Deadline paramètre utilisé
[ ] Prix TWAP vs spot considéré
[ ] Sandwich attack protection
[ ] Pair existence vérifiée avant swap
[ ] Reserves suffisantes vérifiées
[ ] Fee-on-transfer tokens gérés
```

---

## 8. Invariants et Propriétés

### 8.1 Invariants Globaux du Protocole

```solidity
// INVARIANT-G1: Conservation du supply KSKD
// Le total supply de KSKD ne change jamais (sauf burns explicites)
function invariant_G1_totalSupplyConservation() public {
    assertEq(
        kskd.totalSupply() + totalBurned,
        1_000_000_000e18,
        "Total supply must be conserved"
    );
}

// INVARIANT-G2: Somme des balances = Total supply
function invariant_G2_balancesSumToSupply() public {
    uint256 sum = 0;
    for (uint i = 0; i < allHolders.length; i++) {
        sum += kskd.balanceOf(allHolders[i]);
    }
    assertEq(sum, kskd.totalSupply(), "Balances must sum to total supply");
}

// INVARIANT-G3: Pas de création de valeur ex nihilo
function invariant_G3_noValueCreation() public {
    assertLe(
        totalRewardsClaimed,
        totalRewardsEmitted,
        "Cannot claim more than emitted"
    );
}
```

### 8.2 Invariants du Rewards Controller

```solidity
// INVARIANT-R1: User rewards <= User eligible emissions
function invariant_R1_userRewardsBounded() public {
    for (uint i = 0; i < users.length; i++) {
        assertLe(
            rewardsController.getUserRewards(users[i]),
            rewardsController.getUserEligibleEmissions(users[i]),
            "User rewards exceed eligible emissions"
        );
    }
}

// INVARIANT-R2: Sum of user rewards <= Total epoch emissions
function invariant_R2_rewardsSumBounded() public {
    uint256 sum = 0;
    for (uint i = 0; i < users.length; i++) {
        sum += rewardsController.getUserRewards(users[i]);
    }
    assertLe(sum, totalEpochEmissions, "Rewards sum exceeds emissions");
}

// INVARIANT-R3: Undistributed rewards are recycled or burned
function invariant_R3_undistributedHandled() public {
    uint256 distributed = sumAllUserRewards();
    uint256 recycled = rewardsController.recycledRewards();
    uint256 burned = rewardsController.burnedRewards();
    assertEq(
        totalEmissions,
        distributed + recycled + burned,
        "All emissions must be accounted for"
    );
}
```

### 8.3 Invariants de la Gouvernance

```solidity
// INVARIANT-V1: Voting power snapshot immutable
function invariant_V1_snapshotImmutable() public {
    uint256 epochId = governor.currentEpoch();
    uint256 snapshotBefore = strategy.getVotingPower(user, epochId);

    // Simulate actions
    vm.prank(user);
    stKSKDVault.stake(1000e18);

    uint256 snapshotAfter = strategy.getVotingPower(user, epochId);
    assertEq(snapshotBefore, snapshotAfter, "Snapshot must be immutable");
}

// INVARIANT-V2: Total voting weight bounded
function invariant_V2_votingWeightBounded() public {
    uint256 totalWeight = 0;
    for (uint i = 0; i < voters.length; i++) {
        totalWeight += strategy.getVotingPower(voters[i], currentEpoch);
    }
    assertLe(
        totalWeight,
        MAX_POSSIBLE_VOTING_WEIGHT,
        "Total voting weight exceeds maximum"
    );
}

// INVARIANT-V3: Decision params within bounds
function invariant_V3_decisionParamsBounded() public {
    for (uint i = 0; i < 10; i++) {
        (uint16 min, uint16 max) = decisionParams.getRange(Decision(i));
        uint16 current = governor.getDecisionValue(Decision(i));
        assertGe(current, min, "Decision below minimum");
        assertLe(current, max, "Decision above maximum");
    }
}
```

### 8.4 Invariants du Vesting

```solidity
// INVARIANT-VE1: Cannot claim more than vested
function invariant_VE1_claimBoundedByVested() public {
    for (uint i = 0; i < beneficiaries.length; i++) {
        uint256 claimed = vesting.claimed(beneficiaries[i]);
        uint256 vested = vesting.vestedAmount(beneficiaries[i], block.timestamp);
        assertLe(claimed, vested, "Claimed exceeds vested amount");
    }
}

// INVARIANT-VE2: Vesting schedule monotonic
function invariant_VE2_vestingMonotonic() public {
    uint256 t1 = block.timestamp;
    uint256 t2 = t1 + 1 days;

    uint256 vested1 = vesting.vestedAmount(user, t1);
    uint256 vested2 = vesting.vestedAmount(user, t2);

    assertGe(vested2, vested1, "Vesting must be monotonically increasing");
}

// INVARIANT-VE3: Total vested <= Total allocation
function invariant_VE3_totalVestedBounded() public {
    uint256 totalVested = 0;
    for (uint i = 0; i < beneficiaries.length; i++) {
        totalVested += vesting.vestedAmount(beneficiaries[i], block.timestamp);
    }
    assertLe(totalVested, vesting.totalAllocation(), "Vested exceeds allocation");
}
```

### 8.5 Invariants du Staking

```solidity
// INVARIANT-S1: stKSKD supply = KSKD staked
function invariant_S1_stakingRatio() public {
    assertEq(
        stKSKDVault.totalSupply(),
        kskd.balanceOf(address(stKSKDVault)),
        "stKSKD supply must equal staked KSKD"
    );
}

// INVARIANT-S2: User can always unstake their balance
function invariant_S2_unstakeAlwaysPossible() public {
    uint256 userStKSKD = stKSKDVault.balanceOf(user);

    vm.prank(user);
    stKSKDVault.unstake(userStKSKD);

    assertEq(stKSKDVault.balanceOf(user), 0, "User should have 0 stKSKD after full unstake");
}

// INVARIANT-S3: Staking time cannot decrease
function invariant_S3_stakingTimeMonotonic() public {
    uint256 timeBefore = stKSKDVault.getWeightedEntryTime(user);

    // Time passes
    vm.warp(block.timestamp + 1 days);

    uint256 timeAfter = stKSKDVault.getWeightedEntryTime(user);
    assertGe(timeAfter, timeBefore, "Staking time cannot decrease");
}
```

### 8.6 Invariants du Buyback

```solidity
// INVARIANT-B1: Buyback respects slippage
function invariant_B1_slippageRespected() public {
    uint256 oraclePrice = oracle.getPrice(asset);
    uint256 expectedMin = oraclePrice * (10000 - maxSlippageBps) / 10000;

    uint256 amountReceived = supplyAdjustment.adjustSupply(amount);
    uint256 effectivePrice = amount / amountReceived;

    assertGe(effectivePrice, expectedMin, "Slippage exceeded maximum");
}

// INVARIANT-B2: Only burn what was bought
function invariant_B2_burnEqualsBought() public {
    uint256 supplyBefore = kskd.totalSupply();

    supplyAdjustment.adjustSupply(amount);

    uint256 burned = supplyBefore - kskd.totalSupply();
    assertEq(burned, kskdBought, "Burned must equal bought amount");
}
```

---

## 9. Scénarios d'Attaque

### 9.1 Flash Loan Attacks

#### Scénario FL-01: Flash Loan Voting Attack

```
Attaquant: Alice
Objectif: Manipuler un vote de gouvernance

Étapes:
1. Alice emprunte X KSKD via flash loan Aave
2. Alice stake les KSKD dans stKSKDVault
3. Alice vote avec son voting power inflaté
4. Alice unstake et rembourse le flash loan
5. Le vote est passé avec une majorité artificielle

Contrats affectés:
- KaskadGovernor.sol
- StKSKDVault.sol
- KaskadStrategy.sol

Vérifications:
- [ ] Snapshot pris avant le vote ?
- [ ] Délai entre stake et vote ?
- [ ] Flash loan callback vérifié ?
```

#### Scénario FL-02: Flash Loan Reward Manipulation

```
Attaquant: Bob
Objectif: Obtenir plus de rewards que mérité

Étapes:
1. Bob emprunte X KSKD via flash loan
2. Bob dépose comme collatéral dans le lending pool
3. Bob claim ses rewards (calcul basé sur balance actuelle ?)
4. Bob retire et rembourse le flash loan
5. Bob conserve les rewards

Contrats affectés:
- KaskadRewardsController.sol
- KaskadActivityTracker.sol

Vérifications:
- [ ] Rewards basés sur time-weighted balance ?
- [ ] Snapshot des balances utilisé ?
- [ ] Période minimum de dépôt ?
```

### 9.2 Oracle Manipulation

#### Scénario OM-01: TWAP Manipulation

```
Attaquant: Charlie
Objectif: Manipuler le voting weight basé sur TVL

Étapes:
1. Charlie identifie un oracle avec faible liquidité
2. Charlie manipule le prix via un swap important
3. Charlie's TVL contribution est surévaluée
4. Charlie obtient un voting weight disproportionné

Contrats affectés:
- KaskadStrategy.sol (getUsdValue)
- Basket4626.sol

Vérifications:
- [ ] Multi-source oracle ?
- [ ] TWAP vs spot price ?
- [ ] Deviation checks ?
```

#### Scénario OM-02: Stale Price Exploitation

```
Attaquant: Dave
Objectif: Exploiter un prix oracle périmé

Étapes:
1. Dave attend que l'oracle ne soit pas mis à jour
2. Le prix réel a significativement changé
3. Dave exploite la différence prix oracle vs réel
4. Dave profit de l'arbitrage

Vérifications:
- [ ] Staleness check (updatedAt) ?
- [ ] Heartbeat verification ?
- [ ] Fallback mechanism ?
```

### 9.3 MEV / Sandwich Attacks

#### Scénario MEV-01: Buyback Sandwich

```
Attaquant: Eve (MEV bot)
Objectif: Extraire de la valeur du buyback

Étapes:
1. Eve observe une tx adjustSupply() dans le mempool
2. Eve front-run avec un achat de KSKD
3. Le buyback s'exécute, faisant monter le prix
4. Eve back-run avec une vente de KSKD
5. Eve profit de la différence

Contrats affectés:
- SupplyAdjustment.sol

Vérifications:
- [ ] Slippage protection suffisante ?
- [ ] Private mempool utilisé ?
- [ ] Commit-reveal scheme ?
```

### 9.4 Access Control Attacks

#### Scénario AC-01: Privilege Escalation

```
Attaquant: Admin malveillant ou compte compromis
Objectif: Drain les fonds du protocole

Étapes:
1. Admin change les paramètres critiques
2. Admin modifie les adresses de reward/treasury
3. Admin déclenche un drain via les nouvelles adresses
4. Fonds perdus

Vérifications:
- [ ] Timelock sur changements admin ?
- [ ] Multi-sig requis ?
- [ ] Limites sur les changements par période ?
- [ ] Pause mechanism ?
```

### 9.5 Reentrancy Attacks

#### Scénario RE-01: Claim Rewards Reentrancy

```
Attaquant: Frank (via contrat malveillant)
Objectif: Claim les rewards multiple fois

Étapes:
1. Frank déploie un contrat avec callback malveillant
2. Frank claim rewards via son contrat
3. Le callback re-entre dans claimRewards()
4. Frank claim plusieurs fois avant update state

Contrats affectés:
- KaskadRewardsController.sol

Vérifications:
- [ ] ReentrancyGuard utilisé ?
- [ ] Checks-Effects-Interactions pattern ?
- [ ] State update avant transfer ?
```

### 9.6 Economic Attacks

#### Scénario EC-01: Governance Capture

```
Attaquant: Whale (ou groupe coordonné)
Objectif: Prendre le contrôle de la gouvernance

Étapes:
1. Whale accumule 51% du voting power
2. Whale propose des changements favorables
3. Whale vote pour ses propres propositions
4. Whale modifie les paramètres à son avantage

Vérifications:
- [ ] Quorum requirements ?
- [ ] Vote delegation limits ?
- [ ] Time-weighted voting ?
- [ ] Proposal threshold ?
```

#### Scénario EC-02: Emission Drain

```
Attaquant: Early adopter
Objectif: Capturer disproportionnellement les émissions

Étapes:
1. Attaquant est seul dans le protocole early stage
2. Attaquant dépose montant minimum
3. Attaquant reçoit 100% des émissions
4. Attaquant retire avant arrivée d'autres users

Vérifications:
- [ ] Minimum TVL pour émissions ?
- [ ] Emission rate scaling ?
- [ ] Early adopter caps ?
```

---

## 10. Analyse Économique

### 10.1 Paramètres à Simuler

| Paramètre | Range | Impact |
|-----------|-------|--------|
| TVL | $0 - $1B | Émissions, voting weight |
| Prix KSKD | $0.001 - $100 | Buyback efficiency |
| Utilization Rate | 0% - 100% | Interest rates, rewards |
| Epoch Duration | 30 jours | Governance timing |
| Emission Rate | 0.33% - 1.59% | Inflation, APY |

### 10.2 Scénarios de Stress Test

#### Scénario ST-01: Bank Run

```yaml
Nom: Mass Withdrawal
Conditions:
  - 80% des depositors retirent en 24h
  - Prix KSKD chute de 50%

Vérifications:
  - Le protocole reste-t-il solvable ?
  - Les withdrawals sont-ils possibles ?
  - Les liquidations fonctionnent-elles ?
  - Y a-t-il un circuit breaker ?
```

#### Scénario ST-02: Hyperinflation

```yaml
Nom: Emission Overflow
Conditions:
  - Emission rate au maximum (1.59%)
  - Aucun burn pendant 12 mois
  - Prix KSKD stable

Vérifications:
  - L'inflation est-elle soutenable ?
  - Les rewards restent-ils attractifs ?
  - Le buyback compense-t-il ?
```

#### Scénario ST-03: Governance Deadlock

```yaml
Nom: Voting Stalemate
Conditions:
  - 50/50 split sur une décision
  - Whale refuse de voter

Vérifications:
  - Le protocole peut-il fonctionner ?
  - Y a-t-il un mécanisme de tie-break ?
  - Les paramètres par défaut sont-ils sûrs ?
```

### 10.3 Analyse Game Theory

| Acteur | Incentive | Action Optimale | Risque |
|--------|-----------|-----------------|--------|
| Supplier | Yield + rewards | Déposer long-terme | Impermanent loss |
| Borrower | Leverage | Borrow, farm, repay | Liquidation |
| Staker | Voting power + boost | Stake long-terme | Opportunity cost |
| Liquidator | Profit | Monitor + liquidate | Gas wars |
| Voter | Influence | Vote stratégiquement | Coordination cost |

### 10.4 Métriques de Santé

```solidity
// Health metrics à monitorer
struct ProtocolHealth {
    uint256 tvl;                    // Total Value Locked
    uint256 utilizationRate;        // Borrowed / Supplied
    uint256 collateralizationRatio; // Collateral / Debt
    uint256 liquidityRatio;         // Available / Total
    uint256 rewardsSustainability;  // Emissions vs Revenue
    uint256 governanceParticipation;// Votes / Eligible
    uint256 decentralizationIndex;  // Gini coefficient voting
}
```

---

## 11. Livrables

### 11.1 Livrables par Phase

| Phase | Livrable | Format |
|-------|----------|--------|
| Phase 1 | Architecture Diagram | PNG/SVG + Mermaid |
| Phase 1 | Trust Model | Markdown |
| Phase 2 | Slither Report | JSON + Markdown |
| Phase 2 | Mythril Report | JSON |
| Phase 3 | Finding Reports | Markdown per finding |
| Phase 4 | Fuzz Test Suite | Solidity tests |
| Phase 4 | PoC Exploits | Solidity tests |
| Phase 5 | Economic Analysis | Markdown + Python notebooks |
| Phase 6 | Formal Specs | CVL/Halmos |
| Phase 7 | Fix Verification | Markdown |
| Phase 8 | Final Report | PDF + Markdown |

### 11.2 Structure du Rapport Final

```
AUDIT_REPORT/
├── 00_EXECUTIVE_SUMMARY.md
├── 01_SCOPE_AND_METHODOLOGY.md
├── 02_SYSTEM_OVERVIEW.md
├── 03_FINDINGS/
│   ├── CRITICAL/
│   │   ├── C-01_flash_loan_voting.md
│   │   └── C-02_oracle_manipulation.md
│   ├── HIGH/
│   ├── MEDIUM/
│   ├── LOW/
│   └── INFORMATIONAL/
├── 04_GAS_OPTIMIZATIONS.md
├── 05_CODE_QUALITY.md
├── 06_RECOMMENDATIONS.md
├── 07_APPENDICES/
│   ├── A_SLITHER_OUTPUT.md
│   ├── B_TEST_RESULTS.md
│   ├── C_COVERAGE_REPORT.md
│   └── D_TOOL_CONFIGURATIONS.md
└── 08_DISCLAIMER.md
```

### 11.3 Format d'un Finding

```markdown
# [SEVERITY-ID] Title

## Summary
Brief description of the vulnerability.

## Vulnerability Details
Detailed explanation of the issue.

## Impact
What can an attacker achieve?

## Proof of Concept
```solidity
// PoC code demonstrating the exploit
```

## Location
- File: `src/contract.sol`
- Lines: 123-145
- Function: `vulnerableFunction()`

## Recommendation
How to fix the issue.

## References
- Similar issues in other protocols
- Relevant documentation
```

---

## 12. Critères d'Acceptation

### 12.1 Critères de Qualité de l'Audit

| Critère | Minimum Requis | Idéal |
|---------|----------------|-------|
| Couverture du code | 100% in-scope | 100% |
| Faux positifs | < 20% | < 5% |
| Findings documentés | Tous | Tous + PoC |
| Tests de régression | Tous critical/high | Tous findings |
| Vérification des fixes | Tous critical/high | Tous findings |

### 12.2 Critères de Blocage Déploiement

```
BLOCKERS (ne pas déployer si non résolu):
- Toute vulnérabilité CRITICAL
- Toute vulnérabilité HIGH non mitigée
- Absence de pause mechanism
- Absence de timelock sur admin
- Centralisation critique sans multi-sig

WARNINGS (déploiement possible avec acknowledgement):
- Vulnérabilités MEDIUM
- Gas inefficiencies > 100K gas
- Code quality issues

OK TO DEPLOY:
- Vulnérabilités LOW avec mitigation plan
- Informational findings
```

### 12.3 Processus de Validation

```
1. Audit initial complété
2. Findings transmis à l'équipe
3. Équipe implémente les fixes
4. Re-audit des fixes
5. Validation finale
6. Rapport signé
7. Publication (optionnel)
```

---

## Appendices

### A. Glossaire

| Terme | Définition |
|-------|------------|
| TVL | Total Value Locked - valeur totale des assets dans le protocole |
| BPS | Basis Points - 1 BPS = 0.01% |
| Epoch | Période de 30 jours pour la gouvernance et les émissions |
| Flash Loan | Emprunt remboursé dans la même transaction |
| MEV | Maximal Extractable Value - profit extrait via ordering des tx |
| TWAP | Time-Weighted Average Price |
| PoC | Proof of Concept - démonstration d'une vulnérabilité |

### B. Références

- [OWASP Smart Contract Top 10 (2025)](https://scs.owasp.org/sctop10/)
- [Aave V3 Security](https://aave.com/security)
- [Trail of Bits Publications](https://github.com/trailofbits/publications)
- [Foundry Book - Invariant Testing](https://book.getfoundry.sh/forge/invariant-testing)
- [Consensys Smart Contract Best Practices](https://consensys.github.io/smart-contract-best-practices/)

### C. Versions des Outils

| Outil | Version Recommandée |
|-------|---------------------|
| Foundry | Latest stable |
| Slither | 0.10.x |
| Mythril | 0.24.x |
| Echidna | 2.2.x |
| Solidity | 0.8.24 |

---

**Document Version:** 1.0
**Last Updated:** 2026-02-02
**Status:** Draft - En attente de validation
