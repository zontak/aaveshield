# Module 6: PremiumValidatorModule

## Classification
- **Layer**: Hub (Liquidity Core)
- **Severity Coverage**: CRITICAL + HIGH
- **Phase**: Phase 4

## Purpose

The PremiumValidatorModule protects the Hub's premium (interest) accounting system from manipulation by malicious Spokes. In Aave V4, "premium" is the interest that accumulates on drawn (borrowed) assets. Spokes report premium changes to the Hub, but the Hub's validation is insufficient to prevent accounting corruption. This module independently verifies premium deltas and blocks fraudulent premium/deficit operations.

## Security Gaps Addressed

### Gap H1: Premium Delta Manipulation (CRITICAL)

**Location**: `Hub.sol` lines 943-960 (`_validateApplyPremiumDelta`)

**The Problem**: The Hub validates premium deltas with only one equation:
```
premiumRayAfter + restoredPremiumRay == premiumRayBefore
```

This is necessary but NOT sufficient. The equation can be satisfied with infinitely many combinations of `sharesDelta` and `offsetRayDelta`. A malicious Spoke can:
- Decrease `premiumShares` while increasing `premiumOffsetRay` to maintain the equation
- Increase `premiumShares` while decreasing `premiumOffsetRay`
- Create states where future premium calculations overflow or underflow

**Why This Matters**: Premium accounting affects:
1. Interest rates for ALL Spokes on the asset (not just the malicious one)
2. Fee calculations and revenue distribution
3. Draw cap validation (which includes premium in "owed" calculations)
4. Total asset valuation

**AaveShield Protection**: PremiumValidatorModule independently tracks premium state per Spoke and validates that:
- `sharesDelta` magnitude is bounded relative to existing shares
- `offsetRayDelta` is consistent with the share change and current drawnIndex
- The resulting premium state produces non-negative values for all future drawnIndex values within a reasonable range

### Gap H3: Missing Halted Check in refreshPremium() (HIGH)

**Location**: `Hub.sol` lines 360-371

**The Problem**: All Hub operations check `!spoke.halted` except `refreshPremium()`. This allows a halted Spoke (emergency-paused by governance) to continue manipulating premium state:

```solidity
function refreshPremium(uint256 assetId, PremiumDelta calldata premiumDelta) external {
    ...
    require(spoke.active, SpokeNotActive());
    // MISSING: require(!spoke.halted, SpokeHalted());
    require(premiumDelta.restoredPremiumRay == 0, InvalidPremiumChange());
    _applyPremiumDelta(asset, spoke, premiumDelta);  // Still executes!
    ...
}
```

**Attack Scenario**:
1. Admin halts Spoke during market crisis (e.g., oracle failure, suspected exploit)
2. Halted Spoke calls `refreshPremium()` with manipulated offsets
3. Premium state is corrupted while all other operations are blocked
4. When halt is lifted, corrupted premium affects interest calculations for all Spokes

**AaveShield Protection**: PremiumValidatorModule blocks premium updates from halted Spokes and validates that halted Spokes' premium state remains frozen.

### Gap H9: Add Cap Validation Includes Unrealized Fees (MEDIUM)

**Location**: `Hub.sol` lines 814-831

**The Problem**: Add cap validation uses `asset.toAddedAssetsUp(spoke.addedShares)` which subtracts unrealized fees. As unrealized fees grow, the same number of shares maps to fewer reported assets, making the cap check artificially lenient. When fees are later minted, the actual assets exceed the cap.

**AaveShield Protection**: PremiumValidatorModule tracks fee accumulation and alerts when unrealized fees would cause cap violations upon minting.

### Gap H15: Fee Receiver Deactivation Deadlock (MEDIUM)

**Location**: `Hub.sol` lines 718-734

**The Problem**: If the fee receiver Spoke is deactivated, `_mintFeeShares()` reverts (requires active Spoke). This causes `updateAssetConfig()` to revert (it tries to mint fees before changing receiver), creating a deadlock where asset configuration becomes immutable.

**AaveShield Protection**: PremiumValidatorModule monitors fee receiver state and alerts when deactivation would create a deadlock.

## Technical Design

### Core Functions

```solidity
/// Validate a premium delta before it's applied to the Hub
function validatePremiumDelta(
    uint256 assetId,
    address spoke,
    int256 sharesDelta,
    int256 offsetRayDelta,
    uint256 restoredPremiumRay,
    bool isSpokeHalted
) external returns (bool valid, string memory reason);

/// Track premium state after a Hub operation
function recordPremiumState(
    uint256 assetId,
    address spoke,
    uint128 premiumShares,
    int200 premiumOffsetRay,
    uint256 drawnIndex
) external;

/// Verify that premium calculations produce non-negative results
/// for all drawnIndex values up to maxProjectedIndex
function verifyPremiumSolvency(
    uint256 assetId,
    address spoke,
    uint256 maxProjectedIndex
) external view returns (bool solvent, uint256 criticalIndex);

/// Check for fee receiver deadlock risk
function checkFeeReceiverHealth(
    uint256 assetId
) external view returns (bool healthy, string memory risk);

/// Validate that deficit report is backed by actual debt
function validateDeficitReport(
    uint256 assetId,
    address spoke,
    uint256 claimedDrawnShares,
    uint256 claimedPremiumRay
) external view returns (bool valid, string memory reason);
```

### Storage Layout (ERC-7201)

```solidity
/// @custom:storage-location erc7201:aaveshield.module.premiumvalidator
struct PremiumValidatorStorage {
    /// Independent premium state tracking per spoke per asset
    mapping(uint256 assetId => mapping(address spoke => PremiumRecord)) records;
    /// Deficit tracking
    mapping(uint256 assetId => mapping(address spoke => DeficitRecord)) deficitRecords;
    /// Fee receiver health tracking
    mapping(uint256 assetId => FeeReceiverState) feeReceiverStates;
    /// Configuration
    PremiumValidatorConfig config;
}

struct PremiumRecord {
    /// Last known premium shares
    uint128 lastPremiumShares;
    /// Last known premium offset
    int200 lastPremiumOffsetRay;
    /// Last known drawn index at time of record
    uint256 lastDrawnIndex;
    /// Maximum observed premium shares (detects inflation)
    uint128 maxPremiumShares;
    /// Cumulative absolute share changes (detects churn)
    uint256 cumulativeShareChanges;
    /// Block of last update
    uint256 lastUpdateBlock;
    /// Whether the spoke was halted at last update
    bool wasHalted;
}

struct DeficitRecord {
    /// Total deficit reported by this spoke
    uint256 totalReportedDeficit;
    /// Total drawn shares at time of last deficit report
    uint256 drawnSharesAtReport;
    /// Number of deficit reports
    uint256 reportCount;
    /// Last report block
    uint256 lastReportBlock;
}

struct FeeReceiverState {
    address feeReceiver;
    bool feeReceiverActive;
    uint256 unrealizedFees;
    uint256 lastCheckBlock;
}

struct PremiumValidatorConfig {
    /// Maximum allowed premium share change per operation (BPS of current)
    uint256 maxShareChangeBps;
    /// Maximum allowed premium offset change per operation (BPS of current drawn)
    uint256 maxOffsetChangeBps;
    /// Maximum cumulative share churn per time window
    uint256 maxChurnPerWindow;
    uint64 churnWindowDuration;
    /// Solvency projection range (how far ahead to project drawnIndex)
    uint256 solvencyProjectionMultiplier; // e.g., 2x current drawnIndex
    /// Deficit validation
    uint256 maxDeficitReportsPerBlock;
    bool requireDeficitProof;
    /// General
    bool hardMode;
}
```

### Premium Delta Validation Logic

```solidity
/// Independent premium delta validation
function _validateDelta(
    uint256 assetId,
    address spoke,
    int256 sharesDelta,
    int256 offsetRayDelta,
    uint256 restoredPremiumRay,
    bool isSpokeHalted
) internal returns (bool valid, string memory reason) {
    PremiumRecord storage record = _storage().records[assetId][spoke];
    
    // Rule 1: Halted spokes cannot change premium
    if (isSpokeHalted) {
        return (false, "SpokeHaltedCannotChangePremium");
    }
    
    // Rule 2: Share change magnitude must be bounded
    if (record.lastPremiumShares > 0) {
        uint256 absShareDelta = sharesDelta >= 0 ? uint256(sharesDelta) : uint256(-sharesDelta);
        uint256 maxAllowed = (uint256(record.lastPremiumShares) * _storage().config.maxShareChangeBps) / 10000;
        if (absShareDelta > maxAllowed) {
            return (false, "ShareDeltaTooLarge");
        }
    }
    
    // Rule 3: Premium must remain solvent after change
    uint128 newShares = uint128(int128(record.lastPremiumShares) + int128(sharesDelta));
    int200 newOffset = record.lastPremiumOffsetRay + int200(offsetRayDelta);
    
    // Project forward: will premium be non-negative at 2x current drawnIndex?
    uint256 projectedIndex = record.lastDrawnIndex * _storage().config.solvencyProjectionMultiplier;
    int256 projectedPremium = int256(uint256(newShares) * projectedIndex) - int256(newOffset);
    if (projectedPremium < 0) {
        return (false, "PremiumWouldBecomeNegativeAtProjectedIndex");
    }
    
    // Rule 4: Cumulative churn rate limit
    uint256 absChange = sharesDelta >= 0 ? uint256(sharesDelta) : uint256(-sharesDelta);
    record.cumulativeShareChanges += absChange;
    if (record.cumulativeShareChanges > _storage().config.maxChurnPerWindow) {
        return (false, "ExcessivePremiumChurn");
    }
    
    // Rule 5: Offset consistency check
    // The offset change should be consistent with the share change and current index
    // Expected offset change ≈ sharesDelta * drawnIndex (for pure share changes)
    // Allow tolerance for premium restoration
    if (restoredPremiumRay == 0 && sharesDelta != 0) {
        int256 expectedOffsetDelta = sharesDelta * int256(record.lastDrawnIndex);
        int256 offsetDeviation = offsetRayDelta - expectedOffsetDelta;
        uint256 absDeviation = offsetDeviation >= 0 ? uint256(offsetDeviation) : uint256(-offsetDeviation);
        uint256 maxDeviation = uint256(record.lastDrawnIndex) / 100; // 1% tolerance
        if (absDeviation > maxDeviation) {
            return (false, "OffsetDeltaInconsistentWithShareDelta");
        }
    }
    
    return (true, "");
}
```

### Deficit Validation

```solidity
/// Validate that a deficit report corresponds to actual underwater positions
function _validateDeficit(
    uint256 assetId,
    address spoke,
    uint256 claimedDrawnShares,
    uint256 claimedPremiumRay
) internal view returns (bool valid, string memory reason) {
    DeficitRecord storage record = _storage().deficitRecords[assetId][spoke];
    
    // Rule 1: Rate limit deficit reports
    if (record.lastReportBlock == block.number) {
        if (record.reportCount >= _storage().config.maxDeficitReportsPerBlock) {
            return (false, "TooManyDeficitReportsInBlock");
        }
    }
    
    // Rule 2: Claimed drawn shares must not exceed spoke's actual drawn shares
    PremiumRecord storage premRecord = _storage().records[assetId][spoke];
    // Note: We can't directly access Hub state here, but we can compare
    // against our tracked state
    if (claimedDrawnShares > premRecord.lastPremiumShares * 10) {
        // Heuristic: deficit claim is 10x larger than tracked premium activity
        return (false, "DeficitClaimDisproportionate");
    }
    
    // Rule 3: Total reported deficit should be bounded
    uint256 newTotal = record.totalReportedDeficit + claimedPremiumRay;
    // Deficit should not exceed total tracked drawn activity
    if (newTotal > record.drawnSharesAtReport * premRecord.lastDrawnIndex * 2) {
        return (false, "CumulativeDeficitExcessive");
    }
    
    return (true, "");
}
```

### Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `maxShareChangeBps` | uint256 | 5000 | Max 50% premium share change per operation |
| `maxOffsetChangeBps` | uint256 | 5000 | Max 50% offset change per operation |
| `maxChurnPerWindow` | uint256 | varies | Max cumulative share churn per window |
| `churnWindowDuration` | uint64 | 86400 | Churn window (24 hours) |
| `solvencyProjectionMultiplier` | uint256 | 2 | Project solvency at 2x current index |
| `maxDeficitReportsPerBlock` | uint256 | 1 | Max deficit reports per block per spoke |
| `requireDeficitProof` | bool | true | Require deficit to match tracked state |
| `hardMode` | bool | true | Revert on violation |

### Events

```solidity
event PremiumDeltaBlocked(uint256 indexed assetId, address indexed spoke, string reason);
event HaltedSpokeBlocked(uint256 indexed assetId, address indexed spoke);
event PremiumSolvencyRisk(uint256 indexed assetId, address indexed spoke, uint256 criticalIndex);
event ExcessivePremiumChurn(uint256 indexed assetId, address indexed spoke, uint256 cumulativeChanges);
event DeficitReportBlocked(uint256 indexed assetId, address indexed spoke, string reason);
event FeeReceiverDeadlockRisk(uint256 indexed assetId, address feeReceiver);
event OffsetInconsistency(uint256 indexed assetId, address indexed spoke, int256 expected, int256 actual);
```

## Comparison with ShieldPad's VestGuardModule

| Aspect | ShieldPad VestGuardModule | AaveShield PremiumValidatorModule |
|--------|---------------------------|----------------------------------|
| Target | Vesting unlock price impact | Premium/interest accounting integrity |
| Phases | PRE → ACTIVE → POST (temporal) | Continuous monitoring (every operation) |
| Rate limiting | Per-recipient sell limits | Per-spoke premium churn limits |
| Event-driven | Vesting unlock events | Premium delta operations |
| Projection | Fee ramping around events | Solvency projection at future index |
| Cross-validation | N/A | Independent premium recalculation |

## Testing Strategy

1. **Delta Manipulation Tests**: Craft premium deltas that pass Hub validation but fail module validation
2. **Halted Spoke Tests**: Attempt `refreshPremium()` from halted spoke, verify blocking
3. **Solvency Tests**: Create states where premium would go negative at projected index
4. **Churn Tests**: Rapid premium changes exceeding churn limits
5. **Deficit Tests**: Report false deficit exceeding tracked positions
6. **Fee Receiver Tests**: Deactivate fee receiver, verify deadlock detection
7. **Offset Consistency Tests**: Submit offset deltas inconsistent with share changes
8. **Fuzz Tests**: Random premium deltas across 1000+ operations
