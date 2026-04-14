# Module 3: LiquidationGuardModule

## Classification
- **Layer**: Spoke (Lending Markets)
- **Severity Coverage**: CRITICAL + HIGH + MEDIUM
- **Phase**: Phase 2

## Purpose

The LiquidationGuardModule protects against liquidation gaming, dust manipulation attacks, MEV sandwich attacks on liquidations, and post-liquidation health factor violations. Aave V4's new liquidation logic introduces complex bonus interpolation and dust prevention that create exploitable edge cases.

## Security Gaps Addressed

### Gap S2: Liquidation Dust Manipulation (CRITICAL)

**Location**: `LiquidationLogic.sol` lines 620-680

**The Problem**: The dust prevention logic intends to prevent leaving tiny "dust" amounts of collateral or debt after liquidation. However, the rounding behavior can be exploited to force **full collateral liquidation** even when the debt being covered is tiny:

```solidity
// If liquidation would leave dust, liquidate ALL collateral
if (collateralSharesToLiquidate > params.suppliedShares ||
    (leavesCollateralDust && drawnSharesToLiquidate < params.drawnShares)
) {
    collateralSharesToLiquidate = params.suppliedShares;
}
```

**Attack Scenario**:
1. User has: 1,000 USDC supplied as collateral, 900 USDC borrowed (health factor just below 1.0)
2. Attacker calls `liquidationCall()` with `debtToCover = 1 USDC` (minimum)
3. With liquidation bonus (e.g., 5%), attacker gets 1.05 USDC of collateral
4. But dust logic detects remaining collateral (998.95 USDC) leaves "dust" relative to position
5. Dust prevention forces `collateralSharesToLiquidate = params.suppliedShares` (ALL)
6. Attacker receives ALL 1,000 USDC collateral for covering only 1 USDC of debt
7. Net profit: ~999 USDC

**AaveShield Protection**: LiquidationGuardModule validates that the collateral-to-debt ratio of a liquidation is proportional. If dust logic would cause disproportionate collateral seizure (>120% of fair value), the liquidation is reverted.

### Gap S8: Liquidation Bonus Gaming (MEDIUM)

**Location**: `LiquidationLogic.sol` lines 295-315

**The Problem**: The liquidation bonus uses linear interpolation between `healthFactorForMaxBonus` and `HEALTH_FACTOR_LIQUIDATION_THRESHOLD`:

```solidity
if (healthFactor <= healthFactorForMaxBonus) {
    return maxLiquidationBonus;
}
// Linear interpolation to 100% bonus at threshold
```

This creates two exploitable behaviors:
1. **Cliff effect**: At exactly `healthFactorForMaxBonus`, the maximum bonus applies. A tiny adjustment (1 wei of collateral) can swing from partial to maximum bonus.
2. **Gaming via self-liquidation**: A user can manipulate their own health factor to just below the threshold, then self-liquidate via a different address to capture the bonus.

**AaveShield Protection**: LiquidationGuardModule detects same-address-family liquidations (where liquidator and borrower are likely the same entity) and enforces minimum health factor degradation before allowing liquidation.

### Gap S5: No Flash Loan Prevention in Liquidation (HIGH)

**Location**: `Spoke.sol` lines 353-375 (liquidationCall)

**The Problem**: A liquidator can use flash loans to:
1. Flash borrow large amount
2. Temporarily push a position underwater by manipulating market
3. Liquidate at maximum bonus
4. Repay flash loan
All in a single transaction.

**AaveShield Protection**: LiquidationGuardModule tracks per-block liquidation activity and detects flash-loan patterns (large liquidations with immediate same-block repayment).

### Missing: Post-Liquidation Health Factor Verification

**Location**: `LiquidationLogic.sol` line 418

**The Problem**: After liquidation, the code checks if the user is in deficit (`isUserInDeficit`) but does NOT verify that the health factor is actually above the liquidation threshold. A partial liquidation could leave the position still underwater without triggering further protection.

**AaveShield Protection**: LiquidationGuardModule verifies post-liquidation health factor and ensures it meets minimum recovery thresholds.

## Technical Design

### Core Validation Functions

```solidity
/// Validates a liquidation before execution
function validateLiquidation(
    uint256 debtReserveId,
    uint256 collateralReserveId,
    address user,
    address liquidator,
    uint256 debtToCover
) external returns (bool valid, string memory reason);

/// Validates liquidation outcome (post-execution)
function validateLiquidationOutcome(
    uint256 debtReserveId,
    uint256 collateralReserveId,
    address user,
    uint256 collateralSeized,
    uint256 debtCovered,
    uint256 healthFactorAfter
) external returns (bool valid, string memory reason);

/// Detects sandwich patterns on liquidations
function detectLiquidationSandwich(
    uint256 debtReserveId,
    address liquidator
) external view returns (bool detected);

/// Returns fair value ratio for a liquidation
function calculateFairValueRatio(
    uint256 collateralSeized,
    uint256 collateralPrice,
    uint256 debtCovered,
    uint256 debtPrice,
    uint256 liquidationBonus
) external pure returns (uint256 ratioBps);
```

### Storage Layout (ERC-7201)

```solidity
/// @custom:storage-location erc7201:aaveshield.module.liquidationguard
struct LiquidationGuardStorage {
    /// Per-block liquidation tracking
    mapping(uint256 blockNumber => BlockLiquidationState) blockStates;
    /// Per-user liquidation history
    mapping(address user => LiquidationHistory) userHistory;
    /// Configuration
    LiquidationGuardConfig config;
}

struct BlockLiquidationState {
    /// Number of liquidations in this block
    uint256 liquidationCount;
    /// Total collateral seized in this block
    uint256 totalCollateralSeized;
    /// Total debt covered in this block
    uint256 totalDebtCovered;
    /// Liquidators active in this block
    mapping(address => uint256) liquidatorActivity;
    /// Users liquidated in this block
    mapping(address => bool) usersLiquidated;
}

struct LiquidationHistory {
    uint256 lastLiquidationBlock;
    uint256 lastLiquidationTimestamp;
    uint256 totalLiquidations;
    uint256 totalCollateralLost;
}

struct LiquidationGuardConfig {
    /// Maximum collateral-to-debt ratio allowed (BPS, default: 12000 = 120%)
    uint256 maxCollateralDebtRatioBps;
    /// Minimum health factor degradation before liquidation allowed (WAD)
    uint256 minHealthFactorDegradation;
    /// Maximum liquidations per block per user
    uint256 maxLiquidationsPerBlockPerUser;
    /// Maximum total collateral seized per block (USD, WAD)
    uint256 maxCollateralPerBlock;
    /// Minimum post-liquidation health factor (WAD)
    uint256 minPostLiquidationHealthFactor;
    /// Enable self-liquidation detection
    bool detectSelfLiquidation;
    /// Enable sandwich detection
    bool detectSandwich;
    /// Hard mode
    bool hardMode;
}
```

### Dust Manipulation Detection

```solidity
/// Detects if dust prevention logic would cause disproportionate liquidation
function detectDustManipulation(
    uint256 suppliedShares,
    uint256 drawnShares,
    uint256 collateralSharesToLiquidate,
    uint256 drawnSharesToLiquidate,
    uint256 collateralPrice,
    uint256 debtPrice,
    uint256 liquidationBonus
) internal pure returns (bool isDustAttack) {
    // Calculate fair collateral for the debt being covered
    uint256 fairCollateral = (drawnSharesToLiquidate * debtPrice * liquidationBonus) 
        / (collateralPrice * PERCENTAGE_FACTOR);
    
    // If dust logic forces collateral seizure > 120% of fair value, it's an attack
    uint256 ratioBps = (collateralSharesToLiquidate * 10000) / fairCollateral;
    isDustAttack = ratioBps > config.maxCollateralDebtRatioBps;
}
```

### MEV Sandwich Detection on Liquidations

```solidity
/// Detects liquidation sandwich patterns
/// Pattern: Same liquidator does multiple liquidations in one block,
/// or same user is liquidated by multiple liquidators in one block
function detectSandwichPattern(
    address user,
    address liquidator,
    uint256 blockNumber
) internal view returns (bool detected, string memory reason) {
    BlockLiquidationState storage blockState = _storage().blockStates[blockNumber];
    
    // Pattern 1: Same user liquidated multiple times in one block
    if (blockState.usersLiquidated[user]) {
        return (true, "MultiLiquidationSameBlock");
    }
    
    // Pattern 2: Liquidator already active this block with large volume
    if (blockState.liquidatorActivity[liquidator] > 0) {
        uint256 totalActivity = blockState.liquidatorActivity[liquidator];
        if (totalActivity > _storage().config.maxCollateralPerBlock / 2) {
            return (true, "LiquidatorHighVolumeInBlock");
        }
    }
    
    // Pattern 3: Total block liquidation volume exceeds threshold
    if (blockState.totalCollateralSeized > _storage().config.maxCollateralPerBlock) {
        return (true, "BlockLiquidationVolumeExceeded");
    }
    
    return (false, "");
}
```

### Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `maxCollateralDebtRatioBps` | uint256 | 12000 | Max collateral/debt ratio (120%) before dust attack flagged |
| `minHealthFactorDegradation` | uint256 | 0.01e18 | Min HF drop before liquidation allowed |
| `maxLiquidationsPerBlockPerUser` | uint256 | 1 | Max liquidations per user per block |
| `maxCollateralPerBlock` | uint256 | 10_000_000e18 | Max collateral seized per block ($10M) |
| `minPostLiquidationHealthFactor` | uint256 | 1.01e18 | Min HF after liquidation (1.01) |
| `detectSelfLiquidation` | bool | true | Flag same-entity liquidations |
| `detectSandwich` | bool | true | Flag sandwich patterns |
| `hardMode` | bool | true | Revert on violation |

### Events

```solidity
event DustManipulationDetected(address indexed user, address indexed liquidator, uint256 collateralSeized, uint256 debtCovered, uint256 ratioBps);
event LiquidationSandwichDetected(address indexed user, address indexed liquidator, string reason);
event SelfLiquidationDetected(address indexed user, address indexed liquidator);
event PostLiquidationHealthFactorViolation(address indexed user, uint256 healthFactorAfter, uint256 minRequired);
event LiquidationBonusGaming(address indexed user, uint256 healthFactor, uint256 bonusBps);
```

## Comparison with ShieldPad's SandwichGuardModule

| Aspect | ShieldPad SandwichGuardModule | AaveShield LiquidationGuardModule |
|--------|-------------------------------|-----------------------------------|
| Target | Swap sandwich attacks | Liquidation sandwich attacks |
| Detection | Per-block direction tracking | Per-block liquidation tracking |
| Address tracking | First swapper per direction | Liquidator activity per block |
| Cross-address | Opposing direction detection | Multi-liquidator same user detection |
| Same-address | Buy+sell in same block | Self-liquidation detection |
| Response | Punitive fee / revert | Revert / event emission |
| Additional | - | Dust manipulation, HF verification |

## Testing Strategy

1. **Dust Attack Tests**: Craft positions where dust logic forces >120% collateral seizure
2. **Sandwich Tests**: Multiple liquidations on same user within one block
3. **Self-Liquidation Tests**: Liquidator and borrower as same entity (different addresses)
4. **Post-HF Tests**: Verify health factor recovery after partial liquidation
5. **Bonus Gaming Tests**: Health factor manipulation at cliff boundaries
6. **Flash Loan Tests**: Flash loan → manipulate → liquidate → repay pattern
7. **Fuzz Tests**: Random position sizes and liquidation amounts
8. **Integration Tests**: Full liquidation lifecycle with guard validation
