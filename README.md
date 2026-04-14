# AaveShield

Modular security framework for Aave V4's Hub & Spoke architecture.

8 composable security modules protecting against 39 identified security gaps — oracle manipulation, liquidation gaming, flash loan attacks, premium/deficit fraud, utilization spikes, cross-hub desync, and position manager exploits.

## Architecture

```
User → AaveShieldRouter
         ├─ Collect protocol fee (owner-controlled BPS)
         ├─ delegatecall → Module.onBeforeOperation() [each enabled module]
         │    └─ returns guardFee (punitive fee if threat detected)
         ├─ call → Spoke.supply/borrow/withdraw/repay (as Position Manager)
         ├─ delegatecall → Module.onAfterOperation() [each enabled module]
         └─ Split fees: protocolShare → treasury, remainder → Aave reserves
```

## Modules

| # | Module | Protects Against |
|---|--------|-----------------|
| 1 | **HubInvariantModule** | Liquidity conservation violations, share consistency, deficit bounds, premium integrity, cap enforcement |
| 2 | **OracleValidatorModule** | Price staleness, EMA deviation, intra-block manipulation, oracle failures |
| 3 | **LiquidationGuardModule** | Dust attacks, sandwich liquidations, self-liquidation, health factor degradation |
| 4 | **UtilizationBreakerModule** | Utilization spikes (soft/hard circuit breakers), sweep rate limiting, velocity tracking |
| 5 | **PositionGuardModule** | Whale rate limits, reentrancy detection, cross-hub validation |
| 6 | **PremiumValidatorModule** | Premium offset overflow, halted spoke exploitation, deficit fraud |
| 7 | **FlashLoanShieldModule** | 6 flash loan attack patterns, per-block activity tracking |
| 8 | **IntentValidatorModule** | Cross-chain replay, approval verification, atomic multicall |

## Key Design Decisions

- **Delegatecall dispatch** — modules execute in router's storage context via ERC-7201 namespaced storage
- **EIP-1153 transient storage** — pre-operation snapshots at 100 gas vs 20,000 SSTORE
- **Two-tier access control** — Owner controls business (fees, treasury). Spoke admins control security config (modules, thresholds, modes)
- **Soft/hard response modes** — soft mode charges punitive fees, hard mode reverts transactions
- **All parameters runtime-configurable** — no redeployment needed for fees, thresholds, permissions, or module implementations

## Revenue Model

1. **Protocol Fee** — configurable BPS on every operation (default: 5 BPS = 0.05%)
2. **Punitive Fee Share** — when modules detect threats, owner takes configurable share (default: 50%)
3. **Grant/Service Provider** — Aave Governance funding for ongoing security infrastructure

## Build & Test

```bash
forge build
forge test          # 292 tests
forge coverage      # 95-100% source coverage
```

## Test Coverage

| Component | Coverage |
|-----------|----------|
| AaveShieldRouter | 97.35% |
| AaveShieldMath | 100% |
| All 8 Modules | 95-100% |

## Stack

- Solidity 0.8.26 (Cancun EVM)
- Foundry (forge, cast)
- ERC-7201 Namespaced Storage
- EIP-1153 Transient Storage

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Security Analysis](docs/SECURITY_ANALYSIS.md)
- [Grant Proposal](docs/GRANT_PROPOSAL.md)
- [Module Specs](docs/modules/)

## License

MIT
