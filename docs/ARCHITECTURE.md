# AaveShield Architecture

## Overview

AaveShield is a modular security framework for Aave V4's Hub & Spoke architecture. It provides eight composable security modules that protect the protocol against oracle manipulation, liquidation gaming, premium/deficit fraud, flash loan attacks, utilization spikes, cross-hub desynchronization, and position manager exploits.

## The Problem

Aave V4 launched on Ethereum mainnet on March 30, 2026, introducing the Hub & Spoke architecture — a revolutionary design where a central Liquidity Hub coordinates with multiple independent Spoke lending markets. This architecture is powerful but introduces new attack surfaces:

1. **Spoke Trust Problem**: The Hub trusts Spokes to report accurate premium deltas and deficit amounts. A malicious or buggy Spoke can corrupt Hub-level accounting.

2. **Oracle Dependency**: Spokes rely on single-source price feeds with no staleness checks, no deviation detection, and no fallback mechanism.

3. **Liquidation Gaming**: The new liquidation logic has dust manipulation vectors that can force full collateral seizure for tiny debts.

4. **No Flash Loan Prevention**: Unlike Aave V2/V3, V4 has no mechanism preventing flash-loan-powered position manipulation within a single transaction.

5. **Cross-Hub Desynchronization**: Reserves can use different Hubs. No atomic cross-hub health factor verification exists.

6. **Premium Overflow Attacks**: Crafted premium offset values can cause arithmetic reverts, bricking entire assets.

7. **Emergency Gap**: BGD Labs departed April 1, 2026. Their security retainer expires June 1, 2026. No replacement security infrastructure exists.

## Architecture Design

```
AaveShield Framework
│
├── AaveShieldRouter (central coordinator)
│   ├── Module Registry
│   ├── Guard Execution Pipeline
│   ├── Event Emission Layer
│   └── Emergency Controls
│
├── Hub-Level Guards (protect Liquidity Hub integrity)
│   ├── Module 1: HubInvariantModule
│   └── Module 6: PremiumValidatorModule
│
├── Spoke-Level Guards (protect lending markets)
│   ├── Module 2: OracleValidatorModule
│   ├── Module 3: LiquidationGuardModule
│   ├── Module 4: UtilizationBreakerModule
│   ├── Module 5: PositionGuardModule
│   └── Module 7: FlashLoanShieldModule
│
└── Interface-Level Guards (protect user interactions)
    └── Module 8: IntentValidatorModule
```

### Design Principles

1. **Modular Composition**: Each module is independent. Deploy any combination based on threat profile.
2. **Non-Invasive**: AaveShield wraps Aave V4 — it does NOT modify core protocol contracts.
3. **Configurable Response**: Each guard supports soft mode (emit warning + fee) and hard mode (revert transaction).
4. **Gas Efficient**: Modules use ERC-7201 namespaced storage and transient storage (EIP-1153) where possible.
5. **Governance Compatible**: All module configurations are updateable via Aave governance.

### Integration Model

AaveShield operates as a **middleware layer** between users/protocols and Aave V4:

```
User/Protocol
    │
    ▼
AaveShieldRouter
    │
    ├── Pre-Operation Guards (before Spoke/Hub call)
    │   ├── OracleValidatorModule.validate()
    │   ├── FlashLoanShieldModule.checkBlock()
    │   ├── UtilizationBreakerModule.checkThresholds()
    │   └── PositionGuardModule.validatePosition()
    │
    ▼
Aave V4 (Hub/Spoke/PositionManager)
    │
    ├── Post-Operation Guards (after Spoke/Hub call)
    │   ├── HubInvariantModule.verifyInvariants()
    │   ├── PremiumValidatorModule.verifyDeltas()
    │   ├── LiquidationGuardModule.verifyOutcome()
    │   └── IntentValidatorModule.verifyExecution()
    │
    ▼
Operation Complete (or Reverted)
```

## Relationship to ShieldPad (Uniswap V4)

AaveShield applies the same architectural philosophy proven by ShieldPad:

| Concept | ShieldPad (Uniswap V4) | AaveShield (Aave V4) |
|---------|------------------------|----------------------|
| Core Problem | Single hook per pool | Spoke trust model |
| Router Pattern | ShieldPadRouter (delegatecall) | AaveShieldRouter (middleware) |
| Storage Isolation | ERC-7201 per module | ERC-7201 per module |
| Response Modes | Soft (fee) / Hard (revert) | Soft (warn) / Hard (revert) |
| Fee Composition | MAX fee wins | Strictest guard wins |
| Module Count | 5 modules | 8 modules |
| Target Layer | Swap execution | Lending operations |

## Security Scope

AaveShield protects against **39 identified security gaps** across three layers:

- **Hub Layer**: 16 gaps (premium manipulation, deficit fraud, invariant violations)
- **Spoke Layer**: 12 gap categories (oracle attacks, liquidation gaming, reentrancy)
- **Position Manager Layer**: 11 gaps (signature replay, intent manipulation, allowance attacks)

Each module addresses specific subsets of these gaps, documented in detail in the module specifications.
