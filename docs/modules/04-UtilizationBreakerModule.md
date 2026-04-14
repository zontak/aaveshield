# Module 4: UtilizationBreakerModule

## Classification
- **Layer**: Spoke (Lending Markets) + Hub (Liquidity Core)
- **Severity Coverage**: HIGH + MEDIUM
- **Phase**: Phase 3

## Purpose

The UtilizationBreakerModule implements soft and hard circuit breakers that trigger when utilization rates, borrow volumes, or liquidity changes exceed configurable thresholds within rolling time windows. It protects against flash loan attacks that spike utilization, coordinated withdrawal attacks, and abnormal market conditions that could drain Hub liquidity.

## Security Gaps Addressed

### Gap H10: Reinvestment Controller Can Drain Liquidity (HIGH)

**Location**: `Hub.sol` lines 410-442

**The Problem**: The reinvestment controller has unilateral authority to `sweep()` any amount of liquidity — up to 100% — in a single transaction. There is no maximum sweep limit, no per-block rate limit, and no circuit breaker. If the controller is compromised, it can freeze all Spoke operations by removing all available liquidity.

```solidity
function sweep(uint256 assetId, uint256 amount) external {
    require(caller == asset.reinvestmentController, OnlyReinvestmentController());
    asset.liquidity = liquidity.uncheckedSub(amount).toUint120();
    asset.swept += amount.toUint120();
    IERC20(asset.underlying).safeTransfer(msg.sender, amount);
    // No maximum amount check!
    // No rate limit!
    // No circuit breaker!
}
```

**Attack Scenario**:
1. Reinvestment controller is compromised (governance attack or private key compromise)
2. Controller calls `sweep(assetId, totalLiquidity)` — removes ALL liquidity
3. All Spoke `draw()` and `remove()` operations revert (insufficient liquidity)
4. Users cannot withdraw their supplied assets
5. Borrowers cannot be liquidated (no liquidity to pay out)
6. Protocol enters a liquidity crisis

**AaveShield Protection**: UtilizationBreakerModule monitors liquidity levels and triggers circuit breakers when utilization spikes above configurable thresholds. It rate-limits the effective sweep amount per block/per hour.

### Gap S6: Stale Dynamic Config (MEDIUM)

**Location**: `Spoke.sol` lines 748-750

**The Problem**: User positions cache their `dynamicConfigKey`, which defines collateral factors and liquidation parameters. This config refreshes only when health factor is explicitly calculated — NOT on every operation. Between refreshes, users operate under stale parameters.

**Attack Scenario**:
1. Governance lowers collateral factor from 80% to 60% for a volatile asset
2. User's position still uses cached 80% factor until their next health factor check
3. User borrows additional funds against the stale 80% factor
4. Position is immediately undercollateralized under the real 60% factor
5. Protocol absorbs bad debt

**AaveShield Protection**: UtilizationBreakerModule detects utilization rate anomalies that could indicate mass position config staleness and triggers a "refresh required" state.

### Cross-Cutting: Utilization Spike Detection

**The Problem**: A sudden spike in utilization (from 50% to 95%) could indicate:
- Flash loan attack in progress
- Coordinated withdrawal (bank run)
- Market panic causing mass liquidations
- Oracle manipulation creating artificial borrowing demand

No existing AAVE V4 contract monitors utilization rate *velocity* — only the absolute rate matters for interest calculations.

**AaveShield Protection**: UtilizationBreakerModule tracks utilization rate changes over rolling windows and triggers breakers when the rate of change exceeds thresholds.

## Technical Design

### Core Functions

```solidity
/// Check utilization breaker state before a Hub/Spoke operation
function checkBreaker(
    uint256 assetId,
    OperationType opType // SUPPLY, WITHDRAW, BORROW, REPAY, SWEEP, RECLAIM
) external returns (BreakerStatus status);

/// Update volume tracking after an operation
function recordVolume(
    uint256 assetId,
    OperationType opType,
    uint256 amount
) external;

/// Get current utilization rate for an asset
function getCurrentUtilization(uint256 assetId) external view returns (uint256 utilizationBps);

/// Get utilization rate change velocity
function getUtilizationVelocity(uint256 assetId) external view returns (int256 velocityBpsPerHour);

/// Manual breaker reset (governance only)
function resetBreaker(uint256 assetId) external restricted;

/// Check if an asset is in breaker state
function isBreakerActive(uint256 assetId) external view returns (bool soft, bool hard);

enum BreakerStatus { NORMAL, SOFT_BREAKER, HARD_BREAKER }
enum OperationType { SUPPLY, WITHDRAW, BORROW, REPAY, SWEEP, RECLAIM, LIQUIDATION }
```

### Storage Layout (ERC-7201)

```solidity
/// @custom:storage-location erc7201:aaveshield.module.utilizationbreaker
struct UtilizationBreakerStorage {
    /// Per-asset breaker state
    mapping(uint256 assetId => AssetBreakerState) assetStates;
    /// Per-asset configuration
    mapping(uint256 assetId => BreakerConfig) configs;
    /// Global settings
    bool hardMode;
}

struct AssetBreakerState {
    /// Rolling window volume tracking
    uint128 currentWindowBorrowVolume;
    uint128 currentWindowWithdrawVolume;
    uint128 currentWindowSweepVolume;
    uint64 windowStart;
    /// Previous window for comparison
    uint128 previousWindowBorrowVolume;
    uint128 previousWindowWithdrawVolume;
    /// Utilization rate snapshots
    uint256 utilizationAtWindowStart;
    uint256 lastUtilization;
    uint256 lastUtilizationTimestamp;
    /// Breaker state
    bool softBreakerActive;
    bool hardBreakerActive;
    uint64 breakerActivatedAt;
    uint64 breakerAutoResetAt;
}

struct BreakerConfig {
    bool enabled;
    /// Window duration for volume tracking
    uint64 windowDuration; // seconds (default: 1 hour)
    /// Utilization thresholds (BPS)
    uint256 softUtilizationThresholdBps;  // default: 8500 (85%)
    uint256 hardUtilizationThresholdBps;  // default: 9500 (95%)
    /// Utilization velocity thresholds (BPS per hour)
    uint256 softVelocityThresholdBps;  // default: 2000 (20% per hour)
    uint256 hardVelocityThresholdBps;  // default: 4000 (40% per hour)
    /// Volume thresholds per window (asset units)
    uint128 softBorrowVolumeThreshold;
    uint128 hardBorrowVolumeThreshold;
    uint128 softWithdrawVolumeThreshold;
    uint128 hardWithdrawVolumeThreshold;
    /// Sweep rate limits
    uint128 maxSweepPerWindow;  // max sweep amount per window
    uint128 maxSweepPercentageBps; // max sweep as % of liquidity (BPS)
    /// Auto-recovery settings
    uint64 autoResetDuration;  // seconds until breaker auto-resets (default: 1 hour)
    uint256 recoveryUtilizationBps; // utilization must drop below this to auto-reset
    /// Response configuration
    uint256 softBreakerFeeBps;  // additional fee during soft breaker (BPS)
    bool hardBreakerRevertsBorrows;
    bool hardBreakerRevertsWithdrawals;
}
```

### Two-Tier Breaker System

```
Utilization
  100% ─────────────────── HARD BREAKER (reverts borrows, may revert withdrawals)
   95% ─ ─ ─ ─ ─ ─ ─ ─ ─  hardUtilizationThreshold
                           
   85% ─ ─ ─ ─ ─ ─ ─ ─ ─  softUtilizationThreshold
                            SOFT BREAKER (elevated fees on borrows)
   50% ─────────────────── NORMAL OPERATION
    0% ─────────────────── 
```

### Volume Window Tracking

```solidity
/// Rolling window volume accumulation (inherited pattern from ShieldPad CircuitBreakerModule)
function recordAndCheckVolume(
    uint256 assetId,
    OperationType opType,
    uint256 amount
) internal returns (BreakerStatus) {
    AssetBreakerState storage state = _storage().assetStates[assetId];
    BreakerConfig storage config = _storage().configs[assetId];
    
    // Check for window rotation
    if (block.timestamp >= uint256(state.windowStart) + config.windowDuration) {
        // Rotate: save current as previous, reset current
        state.previousWindowBorrowVolume = state.currentWindowBorrowVolume;
        state.previousWindowWithdrawVolume = state.currentWindowWithdrawVolume;
        state.currentWindowBorrowVolume = 0;
        state.currentWindowWithdrawVolume = 0;
        state.currentWindowSweepVolume = 0;
        state.windowStart = uint64(block.timestamp);
        state.utilizationAtWindowStart = state.lastUtilization;
        
        // Check auto-recovery
        if (state.softBreakerActive || state.hardBreakerActive) {
            if (state.lastUtilization <= config.recoveryUtilizationBps) {
                state.softBreakerActive = false;
                state.hardBreakerActive = false;
                emit BreakerAutoRecovered(assetId);
            }
        }
    }
    
    // Accumulate volume
    if (opType == OperationType.BORROW) {
        state.currentWindowBorrowVolume = _safeAdd128(state.currentWindowBorrowVolume, amount);
    } else if (opType == OperationType.WITHDRAW) {
        state.currentWindowWithdrawVolume = _safeAdd128(state.currentWindowWithdrawVolume, amount);
    } else if (opType == OperationType.SWEEP) {
        state.currentWindowSweepVolume = _safeAdd128(state.currentWindowSweepVolume, amount);
        // Validate sweep rate limit
        if (state.currentWindowSweepVolume > config.maxSweepPerWindow) {
            return BreakerStatus.HARD_BREAKER;
        }
    }
    
    // Check volume thresholds
    if (opType == OperationType.BORROW) {
        if (state.currentWindowBorrowVolume > config.hardBorrowVolumeThreshold) {
            state.hardBreakerActive = true;
            return BreakerStatus.HARD_BREAKER;
        }
        if (state.currentWindowBorrowVolume > config.softBorrowVolumeThreshold) {
            state.softBreakerActive = true;
            return BreakerStatus.SOFT_BREAKER;
        }
    }
    
    return BreakerStatus.NORMAL;
}
```

### Utilization Velocity Tracking

```solidity
/// Calculate utilization rate change velocity (BPS per hour)
function calculateVelocity(
    uint256 assetId
) internal view returns (int256 velocityBpsPerHour) {
    AssetBreakerState storage state = _storage().assetStates[assetId];
    
    uint256 elapsed = block.timestamp - state.lastUtilizationTimestamp;
    if (elapsed == 0) return 0;
    
    int256 utilizationChange = int256(state.lastUtilization) - int256(state.utilizationAtWindowStart);
    
    // Normalize to BPS per hour
    velocityBpsPerHour = (utilizationChange * 3600) / int256(elapsed);
}
```

### Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `windowDuration` | uint64 | 3600 | Rolling window (1 hour) |
| `softUtilizationThresholdBps` | uint256 | 8500 | Soft breaker at 85% utilization |
| `hardUtilizationThresholdBps` | uint256 | 9500 | Hard breaker at 95% utilization |
| `softVelocityThresholdBps` | uint256 | 2000 | Soft breaker at 20%/hour velocity |
| `hardVelocityThresholdBps` | uint256 | 4000 | Hard breaker at 40%/hour velocity |
| `maxSweepPerWindow` | uint128 | varies | Max sweep amount per window |
| `maxSweepPercentageBps` | uint128 | 5000 | Max 50% of liquidity swept per window |
| `autoResetDuration` | uint64 | 3600 | Auto-reset after 1 hour |
| `recoveryUtilizationBps` | uint256 | 7000 | Must drop to 70% to auto-reset |
| `softBreakerFeeBps` | uint256 | 500 | 5% additional fee during soft breaker |

### Events

```solidity
event SoftBreakerActivated(uint256 indexed assetId, uint256 utilization, uint256 threshold);
event HardBreakerActivated(uint256 indexed assetId, uint256 utilization, uint256 threshold);
event BreakerAutoRecovered(uint256 indexed assetId);
event BreakerManualReset(uint256 indexed assetId, address admin);
event SweepRateLimitExceeded(uint256 indexed assetId, uint256 sweepAmount, uint256 maxAllowed);
event UtilizationVelocityAlert(uint256 indexed assetId, int256 velocityBpsPerHour, uint256 threshold);
event VolumeThresholdExceeded(uint256 indexed assetId, OperationType opType, uint256 volume, uint256 threshold);
```

## Comparison with ShieldPad's CircuitBreakerModule

| Aspect | ShieldPad CircuitBreakerModule | AaveShield UtilizationBreakerModule |
|--------|-------------------------------|-------------------------------------|
| Metric | Swap volume per window | Utilization rate + borrow/withdraw volume |
| Tiers | Soft + Hard | Soft + Hard |
| Windows | Rolling time window | Rolling time window |
| Velocity | Not tracked | Utilization velocity (BPS/hour) |
| Auto-recovery | Window rotation | Below-threshold + time elapsed |
| Sweep limits | N/A | Rate limiting on reinvestment sweeps |
| Per-operation | Fee or revert | Fee (soft) or revert (hard) per operation type |

## Testing Strategy

1. **Utilization Spike Tests**: Simulate 50% → 95% utilization spike in 10 minutes
2. **Volume Tests**: Borrow volume exceeding soft/hard thresholds
3. **Sweep Tests**: Reinvestment controller attempting to sweep > max per window
4. **Velocity Tests**: Rapid utilization changes triggering velocity breakers
5. **Auto-Recovery Tests**: Utilization drops below threshold, breaker auto-resets
6. **Window Rotation Tests**: Volume tracking across window boundaries
7. **Multi-Asset Tests**: Different breaker states per asset
8. **Governance Tests**: Manual reset by authorized admin
