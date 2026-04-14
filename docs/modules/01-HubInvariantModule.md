# Module 1: HubInvariantModule

## Classification
- **Layer**: Hub (Liquidity Core)
- **Severity Coverage**: CRITICAL + HIGH
- **Phase**: Phase 1

## Purpose

The HubInvariantModule enforces global state consistency invariants on the Aave V4 Liquidity Hub. The Hub uses share-based accounting across multiple assets and Spokes, but performs **zero global invariant verification** after state transitions. This module fills that gap by validating that fundamental accounting equations hold before and after every Hub operation.

## Security Gaps Addressed

### Gap 1: Premium Delta Manipulation (CRITICAL)

**Location**: `Hub.sol` lines 943-960 (`_validateApplyPremiumDelta`)

**The Problem**: When a Spoke calls `restore()` or `reportDeficit()`, it provides a `PremiumDelta` struct containing `sharesDelta`, `offsetRayDelta`, and `restoredPremiumRay`. The Hub's validation only checks that:

```
premiumRayAfter + restoredPremiumRay == premiumRayBefore
```

This equation can be satisfied with **arbitrary** `sharesDelta` and `offsetRayDelta` values as long as the final premium calculation matches. A malicious Spoke can corrupt premium accounting by carefully choosing offset values that satisfy the equation while distorting the underlying share/offset state.

**Attack Scenario**:
1. Malicious Spoke calls `restore(assetId, 0 drawn, premiumDelta{sharesDelta: -X, offsetRayDelta: Y, restoredPremiumRay: 0})`
2. Validation passes because `premiumRayAfter + 0 == premiumRayBefore` holds
3. But `spoke.premiumShares` and `spoke.premiumOffsetRay` are now corrupted
4. All subsequent interest calculations for that asset produce wrong results
5. Other Spokes overpay or underpay interest based on corrupted state

**AaveShield Protection**: HubInvariantModule independently recalculates premium from shares and offset, comparing against the Hub's reported value. Any divergence exceeding a configurable epsilon triggers a revert.

### Gap 2: Deficit Reporting Without Proof (CRITICAL)

**Location**: `Hub.sol` lines 304-329

**The Problem**: A Spoke can call `reportDeficit()` to declare bad debt. The Hub accepts this at face value — no verification that actual bad debt exists. The reported deficit directly increases `asset.deficitRay`, which:
- Suppresses interest rates for all Spokes on that asset
- Allows other Spokes to borrow more cheaply
- Can be "eliminated" by `eliminateDeficit()` using another Spoke's added shares

**Attack Scenario**:
1. Spoke A reports false deficit of 1,000,000 RAY
2. `asset.deficitRay` increases, suppressing interest rate calculation
3. Spoke B (controlled by same attacker) borrows at artificially low rates
4. Attacker profits from rate manipulation across the entire asset

**AaveShield Protection**: HubInvariantModule tracks deficit reports and cross-references them against actual drawn/premium positions. A deficit report that doesn't correspond to actual underwater positions is flagged and reverted.

### Gap 5: reportDeficit vs restore Inconsistency (HIGH)

**Location**: `Hub.sol` lines 282-329

**The Problem**: `restore()` requires actual fund transfer (`require(balance >= liquidity, InsufficientTransferred())`), but `reportDeficit()` is pure accounting with no fund check. Both use identical `_applyPremiumDelta()` logic, but the economic consequences are vastly different.

**AaveShield Protection**: HubInvariantModule validates that deficit increases are proportional to actual debt positions and that the reporting Spoke actually holds the claimed drawn/premium shares.

### Gap 13: Premium Calculation Overflow (HIGH)

**Location**: `Premium.sol` lines 15-25

**The Problem**: `calculatePremiumRay()` performs:
```solidity
return ((premiumShares * drawnIndex).toInt256() - premiumOffsetRay).toUint256();
```

If `premiumOffsetRay` is crafted to make the subtraction result negative, `.toUint256()` reverts. A malicious Spoke can cause this by reporting large premium offsets through `refreshPremium()`, permanently bricking the asset — no operations can be performed because every accrual triggers the revert.

**Attack Scenario**:
1. Spoke calls `refreshPremium()` with huge negative `offsetRayDelta`
2. `spoke.premiumOffsetRay` becomes very negative
3. Next operation on the asset calls `accrue()` → `_calculateAggregatedOwedRay()` → `calculatePremiumRay()`
4. The premium calculation produces a negative result
5. `.toUint256()` reverts
6. **Every future operation on this asset reverts** — the asset is bricked

**AaveShield Protection**: HubInvariantModule validates premium offset bounds before and after operations. Any offset that would cause overflow in future premium calculations is rejected.

### Gap 14: No Global Invariant Checks (HIGH)

**Location**: Entire `Hub.sol` — no invariant verification exists anywhere

**The Problem**: The Hub has no mechanism to verify fundamental accounting equations:
- `liquidity + swept + drawnAmount + premiumAmount == totalBalance` (never checked)
- Total drawn/premium/added shares across all spokes should match asset totals (never checked)
- Deficit should be ≤ total owed (never validated)
- Spoke additions/draws should never exceed caps post-operation (caps only checked pre-operation)

**AaveShield Protection**: HubInvariantModule enforces all four invariant classes after every state-changing operation.

## Technical Design

### Core Invariants Enforced

```solidity
/// Invariant 1: Liquidity Conservation
/// The total assets held by the Hub must equal the sum of all accounting components
/// liquidity + swept == totalBalance - totalDrawn - totalPremium + totalDeficit
function verifyLiquidityConservation(uint256 assetId) external view returns (bool);

/// Invariant 2: Share Consistency
/// Sum of all spoke shares must equal the asset's total shares
/// sum(spoke[i].addedShares) == asset.addedShares (for all active spokes)
/// sum(spoke[i].drawnShares) == asset.drawnShares (for all active spokes)
function verifyShareConsistency(uint256 assetId) external view returns (bool);

/// Invariant 3: Deficit Bounds
/// Reported deficit must not exceed total owed across all spokes
/// asset.deficitRay <= sum(spoke[i].drawnAmount + spoke[i].premiumAmount)
function verifyDeficitBounds(uint256 assetId) external view returns (bool);

/// Invariant 4: Premium Integrity
/// Premium calculation must produce non-negative results for all spokes
/// For each spoke: (premiumShares * drawnIndex) - premiumOffsetRay >= 0
function verifyPremiumIntegrity(uint256 assetId) external view returns (bool);

/// Invariant 5: Cap Enforcement
/// Post-operation, spoke caps must still hold
/// For each spoke: addedAssets <= addCap AND owedAssets <= drawCap
function verifyCapEnforcement(uint256 assetId) external view returns (bool);
```

### Storage Layout (ERC-7201)

```solidity
/// @custom:storage-location erc7201:aaveshield.module.hubinvariant
struct HubInvariantStorage {
    /// Snapshot of asset state before operation
    mapping(uint256 assetId => AssetSnapshot) preOpSnapshots;
    /// Configuration per asset
    mapping(uint256 assetId => InvariantConfig) configs;
    /// Violation history for monitoring
    mapping(uint256 assetId => ViolationLog[]) violations;
    /// Global settings
    bool hardMode; // true = revert on violation, false = emit event only
    uint256 premiumEpsilonRay; // tolerance for premium rounding (default: 1e18 = 1 RAY)
    uint256 liquidityEpsilonWei; // tolerance for liquidity rounding
}

struct AssetSnapshot {
    uint120 liquidity;
    uint120 swept;
    uint200 deficitRay;
    uint128 addedShares;
    uint128 drawnShares;
    uint256 drawnIndex;
    uint256 blockNumber;
}

struct InvariantConfig {
    bool enabled;
    bool checkLiquidity;
    bool checkShares;
    bool checkDeficit;
    bool checkPremium;
    bool checkCaps;
    uint256 maxDeficitIncreasePerBlock; // rate limit on deficit growth
}
```

### Key Functions

```solidity
/// Called BEFORE a Hub operation to snapshot state
function beforeHubOperation(uint256 assetId) external;

/// Called AFTER a Hub operation to verify invariants
function afterHubOperation(uint256 assetId) external returns (bool valid);

/// Validates a specific premium delta before it's applied
function validatePremiumDelta(
    uint256 assetId,
    address spoke,
    int256 sharesDelta,
    int256 offsetRayDelta,
    uint256 restoredPremiumRay
) external view returns (bool valid, string memory reason);

/// Validates a deficit report before it's applied
function validateDeficitReport(
    uint256 assetId,
    address spoke,
    uint256 drawnShares,
    uint256 restoredPremiumRay
) external view returns (bool valid, string memory reason);

/// Returns current invariant status for monitoring dashboards
function getInvariantStatus(uint256 assetId) external view returns (
    bool liquidityOk,
    bool sharesOk,
    bool deficitOk,
    bool premiumOk,
    bool capsOk
);
```

### Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `hardMode` | bool | true | Revert on violation (false = emit event only) |
| `premiumEpsilonRay` | uint256 | 1e18 | Tolerance for premium rounding differences |
| `liquidityEpsilonWei` | uint256 | 1000 | Tolerance for liquidity rounding (wei) |
| `maxDeficitIncreasePerBlock` | uint256 | 1e24 | Max deficit increase per block per asset |
| `checkLiquidity` | bool | true | Enable liquidity conservation check |
| `checkShares` | bool | true | Enable share consistency check |
| `checkDeficit` | bool | true | Enable deficit bounds check |
| `checkPremium` | bool | true | Enable premium integrity check |
| `checkCaps` | bool | true | Enable cap enforcement check |

### Events

```solidity
event InvariantViolation(uint256 indexed assetId, string invariantName, uint256 expected, uint256 actual);
event PremiumDeltaRejected(uint256 indexed assetId, address indexed spoke, string reason);
event DeficitReportRejected(uint256 indexed assetId, address indexed spoke, uint256 reportedAmount);
event AssetBrickingPrevented(uint256 indexed assetId, address indexed spoke, int256 offsetRayDelta);
```

## Integration Guide

### Deployment

```solidity
// 1. Deploy module
HubInvariantModule module = new HubInvariantModule(hubAddress);

// 2. Configure per asset
module.configureAsset(assetId, InvariantConfig({
    enabled: true,
    checkLiquidity: true,
    checkShares: true,
    checkDeficit: true,
    checkPremium: true,
    checkCaps: true,
    maxDeficitIncreasePerBlock: 1e24 // ~1M USD in RAY
}));

// 3. Register with AaveShieldRouter
router.registerModule(module.moduleId(), address(module));
```

### Gas Estimates

| Check | Gas Cost (estimated) |
|-------|---------------------|
| Liquidity Conservation | ~15,000 |
| Share Consistency (per spoke) | ~8,000 |
| Deficit Bounds | ~5,000 |
| Premium Integrity (per spoke) | ~12,000 |
| Cap Enforcement (per spoke) | ~10,000 |
| **Total (5 spokes)** | **~170,000** |

## Testing Strategy

1. **Unit Tests**: Each invariant check tested independently with valid/invalid state
2. **Fuzz Tests**: Random premium deltas to verify detection of violations
3. **Invariant Tests**: Forge invariant testing across 500+ state transitions
4. **Integration Tests**: Full Hub operation lifecycle with invariant verification
5. **Attack Simulations**: Reproduce each attack scenario and verify detection
