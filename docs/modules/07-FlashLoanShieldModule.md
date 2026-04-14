# Module 7: FlashLoanShieldModule

## Classification
- **Layer**: Spoke (Lending Markets)
- **Severity Coverage**: HIGH
- **Phase**: Phase 2

## Purpose

The FlashLoanShieldModule detects and prevents flash loan-powered attacks on Aave V4 positions. Unlike Aave V2/V3 which had explicit flash loan functionality, V4 has **no flash loan prevention mechanism**. An attacker can use external flash loans (from Aave V3, Balancer, Uniswap V4, or MakerDAO) to perform complex position manipulation within a single transaction, including artificial liquidations, interest rate manipulation, and position state corruption.

## Security Gaps Addressed

### Gap S5: No Flash Loan Prevention (HIGH)

**Location**: `Spoke.sol` — all user interaction functions

**The Problem**: Aave V4 uses `ReentrancyGuardTransient` to prevent same-contract reentrancy, but this does NOT prevent flash loan attacks because:

1. Flash loans are taken from EXTERNAL protocols (not Aave V4 itself)
2. The attacker's operations are sequential within the Spoke's context
3. Each Spoke call completes fully before the next one starts
4. There is no mechanism to detect that the caller is operating within a flash loan

**Attack Patterns**:

**Pattern A: Self-Liquidation via Flash Loan**
```
1. Flash borrow 10,000 USDC from Balancer (0% fee)
2. Supply 10,000 USDC as collateral on Aave V4 Spoke
3. Borrow 8,000 DAI against the collateral
4. Use 8,000 DAI to crash the DAI/USDC price on a DEX
5. Oracle reports lower collateral value → position liquidatable
6. Liquidate own position from different address → capture bonus
7. Repay flash loan
8. Net profit: liquidation bonus minus flash loan overhead
```

**Pattern B: Interest Rate Manipulation**
```
1. Flash borrow 50,000,000 USDC
2. Supply to Aave V4 Hub → utilization drops dramatically
3. Interest rates drop (based on utilization curve)
4. Borrow at artificially low rate (locks in rate for variable)
5. Withdraw flash loan amount
6. Repay flash loan
7. Net effect: position borrowed at manipulated low rate
```

**Pattern C: Liquidation Front-Running**
```
1. Monitor mempool for liquidation transactions
2. Flash borrow
3. Front-run: supply to increase user's health factor (prevent liquidation)
4. Perform own arbitrage operation
5. Withdraw supply (user becomes liquidatable again)
6. Back-run: liquidate the user
7. Repay flash loan
```

**AaveShield Protection**: FlashLoanShieldModule tracks per-block position changes and detects patterns characteristic of flash loan attacks: positions that are created and significantly modified within the same block, large intra-block supply/withdraw cycles, and addresses that both supply and borrow in the same block.

### Gap PM5: Reentrancy in TakerPositionManager Allowance Updates (HIGH)

**Location**: `TakerPositionManager.sol` — `withdrawOnBehalfOf()`, `borrowOnBehalfOf()`

**The Problem**: Allowances are updated AFTER Spoke calls. If the Spoke triggers any callback mechanism, the allowance state is stale during the callback.

**AaveShield Protection**: FlashLoanShieldModule's per-block tracking would detect any anomalous position changes resulting from reentrancy exploitation.

## Technical Design

### Core Detection Functions

```solidity
/// Record a position operation and check for flash loan patterns
function recordAndCheck(
    address user,
    uint256 reserveId,
    OperationType opType,
    uint256 amount,
    address caller
) external returns (FlashLoanStatus status);

/// Check if an address is exhibiting flash loan patterns in this block
function isFlashLoanSuspected(
    address user
) external view returns (bool suspected, string memory pattern);

/// Get block activity summary for an address
function getBlockActivity(
    address user,
    uint256 blockNumber
) external view returns (BlockActivity memory);

enum FlashLoanStatus { CLEAN, SUSPICIOUS, FLASH_LOAN_DETECTED }
```

### Storage Layout (ERC-7201)

```solidity
/// @custom:storage-location erc7201:aaveshield.module.flashloanshield
struct FlashLoanShieldStorage {
    /// Per-block activity tracking per address
    mapping(uint256 blockNumber => mapping(address user => BlockActivity)) blockActivities;
    /// Per-block global statistics
    mapping(uint256 blockNumber => BlockGlobalState) blockGlobals;
    /// Configuration
    FlashLoanShieldConfig config;
}

struct BlockActivity {
    /// Operations performed in this block
    uint8 supplyCount;
    uint8 withdrawCount;
    uint8 borrowCount;
    uint8 repayCount;
    uint8 liquidationCount;
    /// Volumes per operation type
    uint128 totalSupplied;
    uint128 totalWithdrawn;
    uint128 totalBorrowed;
    uint128 totalRepaid;
    /// Reserves touched
    uint8 reservesTouched;
    /// Net position change (supply - withdraw)
    int256 netPositionChange;
    /// Whether this address both supplied and borrowed in same block
    bool supplyAndBorrow;
    /// Whether this address both supplied and withdrew in same block
    bool supplyAndWithdraw;
    /// First operation timestamp in block
    uint64 firstOperationTimestamp;
    /// Addresses this user interacted with (for self-liquidation detection)
    address[] liquidatedUsers;
    address[] liquidatedByAddresses;
}

struct BlockGlobalState {
    /// Total operations in this block
    uint256 totalOperations;
    /// Total volume across all users
    uint256 totalVolume;
    /// Number of unique users active
    uint256 activeUsers;
    /// Whether any flash loan pattern was detected
    bool flashLoanDetected;
}

struct FlashLoanShieldConfig {
    /// Maximum supply+withdraw in same block before flagging (USD, WAD)
    uint256 maxSameBlockSupplyWithdraw;
    /// Maximum operations per address per block
    uint8 maxOperationsPerBlock;
    /// Maximum reserves an address can touch in one block
    uint8 maxReservesPerBlock;
    /// Minimum net position change (if supply then withdraw, net should be positive)
    bool requirePositiveNetChange;
    /// Detection sensitivity
    bool detectSupplyAndBorrow;      // Flag if same address supplies and borrows same block
    bool detectSupplyAndWithdraw;    // Flag if same address supplies and withdraws same block
    bool detectCrossAddressLiquidation; // Flag if liquidator also supplied in same block
    /// Response mode
    bool hardMode;
    uint256 suspiciousFee;  // Additional fee for suspicious transactions (BPS)
}
```

### Flash Loan Pattern Detection

```solidity
/// Core pattern detection logic
function _detectPattern(
    address user,
    uint256 blockNumber
) internal view returns (FlashLoanStatus, string memory) {
    BlockActivity storage activity = _storage().blockActivities[blockNumber][user];
    FlashLoanShieldConfig storage config = _storage().config;
    
    // Pattern 1: Supply-and-Withdraw in same block
    // Classic flash loan: supply collateral, borrow, withdraw collateral
    if (activity.supplyAndWithdraw && config.detectSupplyAndWithdraw) {
        uint256 cycleVolume = Math.min(activity.totalSupplied, activity.totalWithdrawn);
        if (cycleVolume > config.maxSameBlockSupplyWithdraw) {
            return (FlashLoanStatus.FLASH_LOAN_DETECTED, "SupplyWithdrawCycle");
        }
    }
    
    // Pattern 2: Supply-and-Borrow in same block
    // Leverage attack: supply, borrow, supply more (loop)
    if (activity.supplyAndBorrow && config.detectSupplyAndBorrow) {
        return (FlashLoanStatus.SUSPICIOUS, "SupplyBorrowSameBlock");
    }
    
    // Pattern 3: Excessive operations in one block
    uint8 totalOps = activity.supplyCount + activity.withdrawCount +
                     activity.borrowCount + activity.repayCount + activity.liquidationCount;
    if (totalOps > config.maxOperationsPerBlock) {
        return (FlashLoanStatus.FLASH_LOAN_DETECTED, "ExcessiveOperations");
    }
    
    // Pattern 4: Net negative position change with high volume
    // Supply $10M then withdraw $10M → net change ~$0 but huge volume
    if (activity.netPositionChange <= 0 && 
        activity.totalSupplied > config.maxSameBlockSupplyWithdraw) {
        return (FlashLoanStatus.FLASH_LOAN_DETECTED, "NegativeNetHighVolume");
    }
    
    // Pattern 5: Cross-address liquidation pattern
    // Address A supplies, Address B gets liquidated by Address A in same block
    if (config.detectCrossAddressLiquidation && activity.liquidatedUsers.length > 0) {
        if (activity.supplyCount > 0) {
            return (FlashLoanStatus.FLASH_LOAN_DETECTED, "SupplyThenLiquidate");
        }
    }
    
    // Pattern 6: Too many reserves touched
    if (activity.reservesTouched > config.maxReservesPerBlock) {
        return (FlashLoanStatus.SUSPICIOUS, "TooManyReservesTouched");
    }
    
    return (FlashLoanStatus.CLEAN, "");
}
```

### Self-Liquidation Detection

```solidity
/// Detect potential self-liquidation via separate addresses
function detectSelfLiquidation(
    address liquidator,
    address borrower,
    uint256 blockNumber
) internal view returns (bool detected) {
    BlockActivity storage liqActivity = _storage().blockActivities[blockNumber][liquidator];
    BlockActivity storage borActivity = _storage().blockActivities[blockNumber][borrower];
    
    // Heuristic 1: Both addresses active in same block
    if (liqActivity.firstOperationTimestamp > 0 && borActivity.firstOperationTimestamp > 0) {
        // Heuristic 2: Liquidator supplied in same block as liquidation
        if (liqActivity.supplyCount > 0 && liqActivity.liquidationCount > 0) {
            return true;
        }
        // Heuristic 3: Borrower withdrew in same block they were liquidated
        if (borActivity.withdrawCount > 0 && borActivity.liquidatedByAddresses.length > 0) {
            return true;
        }
    }
    
    return false;
}
```

### Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `maxSameBlockSupplyWithdraw` | uint256 | 1_000_000e18 | Max supply+withdraw cycle volume per block ($1M) |
| `maxOperationsPerBlock` | uint8 | 5 | Max operations per address per block |
| `maxReservesPerBlock` | uint8 | 3 | Max reserves touched per block |
| `requirePositiveNetChange` | bool | false | Require positive net position change |
| `detectSupplyAndBorrow` | bool | true | Flag supply+borrow in same block |
| `detectSupplyAndWithdraw` | bool | true | Flag supply+withdraw in same block |
| `detectCrossAddressLiquidation` | bool | true | Flag supply+liquidate pattern |
| `hardMode` | bool | false | Soft mode by default (flash loans have legitimate uses) |
| `suspiciousFee` | uint256 | 100 | 1% additional fee for suspicious TXs |

### Events

```solidity
event FlashLoanPatternDetected(address indexed user, uint256 blockNumber, string pattern, uint256 volume);
event SelfLiquidationSuspected(address indexed liquidator, address indexed borrower, uint256 blockNumber);
event ExcessiveBlockActivity(address indexed user, uint256 blockNumber, uint8 operationCount);
event SupplyWithdrawCycleDetected(address indexed user, uint256 blockNumber, uint256 cycleVolume);
event SuspiciousTransaction(address indexed user, uint256 blockNumber, string reason, uint256 additionalFee);
```

## Comparison with ShieldPad's OracleShieldModule (Flash Loan Detection)

| Aspect | ShieldPad OracleShieldModule | AaveShield FlashLoanShieldModule |
|--------|------------------------------|----------------------------------|
| Detection method | Intra-block price deviation | Per-block operation tracking |
| Metrics | sqrtPriceX96 deviation from EMA | Supply/withdraw/borrow volumes & counts |
| Pattern types | Price manipulation only | 6 distinct attack patterns |
| Self-liquidation | N/A (swaps only) | Cross-address heuristic detection |
| Block tracking | Block start price vs current | Full per-address activity ledger |
| Response | Fee / revert | Fee / revert (soft by default) |

## Important Design Note

Flash loans have legitimate DeFi uses (collateral swaps, debt refinancing, arbitrage). This module defaults to **soft mode** (event + fee) rather than hard mode (revert) to avoid blocking legitimate users. The configurable fee creates an economic cost for attackers while allowing power users to continue operations.

## Testing Strategy

1. **Supply-Withdraw Cycle**: Supply $10M, borrow $8M, withdraw $9.5M in one TX
2. **Self-Liquidation**: Two addresses perform coordinated supply → borrow → liquidate
3. **Rate Manipulation**: Large supply to drop utilization, borrow at low rate, withdraw
4. **Operation Limit**: Execute 10+ operations in one block from same address
5. **Legitimate Use Cases**: Normal supply+borrow for leverage should NOT be flagged below thresholds
6. **Cross-Reserve**: Touch 5+ reserves in one block
7. **Integration Tests**: Full flash loan scenario using Balancer/Aave V3 flash loans on fork
