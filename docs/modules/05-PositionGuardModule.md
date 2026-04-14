# Module 5: PositionGuardModule

## Classification
- **Layer**: Spoke (Lending Markets)
- **Severity Coverage**: CRITICAL + HIGH + MEDIUM
- **Phase**: Phase 3

## Purpose

The PositionGuardModule protects individual user positions against cross-hub desynchronization, reentrancy through Hub callbacks, stale configuration exploitation, and whale manipulation. It operates at the Spoke level to validate position state consistency before and after lending operations.

## Security Gaps Addressed

### Gap S3: Cross-Hub Position Desynchronization (CRITICAL)

**Location**: `Spoke.sol` lines 122-161, 278-306

**The Problem**: In Aave V4, each reserve can use a DIFFERENT Hub (`reserve.hub`). A user's health factor is calculated by aggregating collateral and debt across ALL reserves, but each Hub operates independently with its own liquidity pool. There is no atomic cross-hub verification.

```solidity
// Reserve 1 uses Hub A
// Reserve 2 uses Hub B
// User borrows from Hub A using collateral in Hub B
// If Hub A drains, Hub B still shows collateral as valid
// Liquidation of Hub A debt fails because Hub A has no liquidity
// Position is permanently inconsistent
```

**Attack Scenario**:
1. User deposits 10,000 USDC as collateral in Reserve-1 (Hub-A)
2. User borrows 8,000 DAI from Reserve-2 (Hub-B)
3. Hub-A gets drained by other operations (sweep, mass withdrawals)
4. User's collateral is "locked" in Hub-A with no liquidity to withdraw
5. Liquidator tries to liquidate: needs collateral from Hub-A, but Hub-A can't provide it
6. Position enters permanent bad state — collateral exists on paper but is illiquid

**AaveShield Protection**: PositionGuardModule verifies cross-hub liquidity availability before allowing borrows that create multi-hub positions. It maintains a minimum liquidity buffer requirement per cross-hub position.

### Gap S4: Reentrancy via Hub Callbacks (HIGH)

**Location**: `Spoke.sol` lines 229-306

**The Problem**: The Spoke makes external calls to the Hub during borrow and withdraw operations:
```solidity
uint256 drawnShares = hub.draw(reserve.assetId, amount, msg.sender);  // External call
// State updates happen AFTER this call
```

Although `ReentrancyGuardTransient` is used, the Hub itself could potentially trigger callbacks (e.g., through token hooks on the `safeTransfer`, or if the Hub is a complex contract with hooks). If a callback re-enters the Spoke, position state may be stale.

**AaveShield Protection**: PositionGuardModule snapshots position state before Hub calls and validates consistency after. Any unexpected state change during a Hub call triggers a revert.

### Gap S6: Stale Dynamic Config (MEDIUM)

**Location**: `Spoke.sol` lines 748-750

**The Problem**: `userPosition.dynamicConfigKey` refreshes only during explicit health factor calculations. Between refreshes, users operate with cached collateral factors that may be outdated.

**AaveShield Protection**: PositionGuardModule checks if a position's dynamic config is stale (based on block number or time since last refresh) and forces a refresh before allowing operations that depend on collateral factors.

### Cross-Cutting: Whale Position Manipulation

**The Problem**: A single large position can significantly impact Hub liquidity and utilization rates. A whale adding/removing large amounts of collateral or debt in rapid succession can:
- Manipulate interest rates for other borrowers
- Force other positions into liquidation by spiking utilization
- Exploit rate differentials across Spokes

**AaveShield Protection**: PositionGuardModule implements rate limiting on position size changes, preventing any single address from changing their position by more than a configurable percentage per time window.

## Technical Design

### Core Functions

```solidity
/// Validate a position before a Spoke operation
function validatePosition(
    address user,
    uint256 reserveId,
    OperationType opType,
    uint256 amount
) external returns (bool valid, string memory reason);

/// Validate cross-hub consistency for a position
function validateCrossHubPosition(
    address user,
    uint256[] calldata reserveIds
) external view returns (bool consistent, string memory reason);

/// Check if position's dynamic config is stale
function isConfigStale(
    address user,
    uint256 reserveId
) external view returns (bool stale, uint256 lastRefreshBlock, uint256 currentBlock);

/// Snapshot position state before Hub call (reentrancy detection)
function snapshotBeforeHubCall(
    address user,
    uint256 reserveId
) external;

/// Verify position state after Hub call (reentrancy detection)
function verifyAfterHubCall(
    address user,
    uint256 reserveId
) external returns (bool consistent);

/// Check whale rate limits
function checkRateLimit(
    address user,
    uint256 reserveId,
    OperationType opType,
    uint256 amount
) external returns (bool allowed, uint256 remainingAllowance);
```

### Storage Layout (ERC-7201)

```solidity
/// @custom:storage-location erc7201:aaveshield.module.positionguard
struct PositionGuardStorage {
    /// Pre-Hub-call snapshots for reentrancy detection
    mapping(bytes32 => PositionSnapshot) snapshots; // key: keccak256(user, reserveId)
    /// Rate limiting per user per reserve
    mapping(bytes32 => RateLimitState) rateLimits; // key: keccak256(user, reserveId)
    /// Cross-hub tracking
    mapping(address user => CrossHubState) crossHubStates;
    /// Configuration
    PositionGuardConfig config;
}

struct PositionSnapshot {
    uint256 suppliedShares;
    uint256 drawnShares;
    uint256 premiumDebtRay;
    uint256 blockNumber;
    bool active; // true if snapshot is taken but not yet verified
}

struct RateLimitState {
    uint128 supplyChangedInWindow;
    uint128 borrowChangedInWindow;
    uint64 windowStart;
    uint64 lastOperationTimestamp;
}

struct CrossHubState {
    /// Hubs this user has positions in
    address[] activeHubs;
    /// Minimum liquidity requirement per hub (set at borrow time)
    mapping(address hub => uint256) minLiquidityRequired;
    /// Last cross-hub validation block
    uint256 lastValidationBlock;
}

struct PositionGuardConfig {
    /// Rate limiting
    uint256 maxSupplyChangePerWindowBps; // max supply change as % of current (BPS)
    uint256 maxBorrowChangePerWindowBps; // max borrow change as % of current (BPS)
    uint64 rateLimitWindowDuration;      // rolling window (seconds)
    uint256 whaleThreshold;              // USD value above which rate limits apply
    /// Cross-hub settings
    uint256 minCrossHubLiquidityBps;     // min Hub liquidity as % of position (BPS)
    bool enforceCrossHubChecks;
    /// Config staleness
    uint256 maxConfigAge;                // max blocks before config refresh required
    /// General
    bool hardMode;
}
```

### Cross-Hub Validation

```solidity
/// Validates that all Hubs backing a user's position have sufficient liquidity
function validateCrossHubLiquidity(
    address user,
    uint256[] calldata reserveIds,
    address spoke
) internal view returns (bool valid, string memory reason) {
    CrossHubState storage crossHub = _storage().crossHubStates[user];
    
    for (uint256 i = 0; i < reserveIds.length; i++) {
        address hub = ISpoke(spoke).getReserveHub(reserveIds[i]);
        uint256 assetId = ISpoke(spoke).getReserveAssetId(reserveIds[i]);
        
        // Check Hub has sufficient liquidity
        uint256 hubLiquidity = IHub(hub).getAssetLiquidity(assetId);
        uint256 userPositionValue = ISpoke(spoke).getUserSuppliedAssets(reserveIds[i], user);
        
        uint256 requiredLiquidity = (userPositionValue * _storage().config.minCrossHubLiquidityBps) / 10000;
        
        if (hubLiquidity < requiredLiquidity) {
            return (false, "InsufficientCrossHubLiquidity");
        }
    }
    
    return (true, "");
}
```

### Reentrancy Detection via Snapshots

```solidity
/// Take snapshot before Hub external call
function snapshot(address user, uint256 reserveId, address spoke) internal {
    bytes32 key = keccak256(abi.encode(user, reserveId));
    PositionSnapshot storage snap = _storage().snapshots[key];
    
    snap.suppliedShares = ISpoke(spoke).getUserSuppliedShares(reserveId, user);
    snap.drawnShares = ISpoke(spoke).getUserDrawnShares(reserveId, user);
    snap.blockNumber = block.number;
    snap.active = true;
}

/// Verify state consistency after Hub external call
function verifySnapshot(address user, uint256 reserveId, address spoke, OperationType opType) internal returns (bool) {
    bytes32 key = keccak256(abi.encode(user, reserveId));
    PositionSnapshot storage snap = _storage().snapshots[key];
    
    require(snap.active, "NoActiveSnapshot");
    require(snap.blockNumber == block.number, "SnapshotStale");
    
    snap.active = false;
    
    uint256 currentSupplied = ISpoke(spoke).getUserSuppliedShares(reserveId, user);
    uint256 currentDrawn = ISpoke(spoke).getUserDrawnShares(reserveId, user);
    
    // For a borrow operation: supplied should be unchanged, drawn should increase
    if (opType == OperationType.BORROW) {
        if (currentSupplied != snap.suppliedShares) return false; // Unexpected supply change
        if (currentDrawn <= snap.drawnShares) return false;       // Drawn should have increased
    }
    // For a supply operation: drawn should be unchanged, supplied should increase
    else if (opType == OperationType.SUPPLY) {
        if (currentDrawn != snap.drawnShares) return false;
        if (currentSupplied <= snap.suppliedShares) return false;
    }
    
    return true;
}
```

### Whale Rate Limiting

```solidity
/// Check and enforce rate limits for large position changes
function enforceRateLimit(
    address user,
    uint256 reserveId,
    OperationType opType,
    uint256 amount,
    uint256 currentPositionValue
) internal returns (bool allowed) {
    // Only apply to whale positions
    if (currentPositionValue < _storage().config.whaleThreshold) return true;
    
    bytes32 key = keccak256(abi.encode(user, reserveId));
    RateLimitState storage rl = _storage().rateLimits[key];
    
    // Window rotation
    if (block.timestamp >= uint256(rl.windowStart) + _storage().config.rateLimitWindowDuration) {
        rl.supplyChangedInWindow = 0;
        rl.borrowChangedInWindow = 0;
        rl.windowStart = uint64(block.timestamp);
    }
    
    uint256 maxChange;
    if (opType == OperationType.SUPPLY || opType == OperationType.WITHDRAW) {
        maxChange = (currentPositionValue * _storage().config.maxSupplyChangePerWindowBps) / 10000;
        uint256 newTotal = uint256(rl.supplyChangedInWindow) + amount;
        if (newTotal > maxChange) return false;
        rl.supplyChangedInWindow = uint128(newTotal);
    } else if (opType == OperationType.BORROW || opType == OperationType.REPAY) {
        maxChange = (currentPositionValue * _storage().config.maxBorrowChangePerWindowBps) / 10000;
        uint256 newTotal = uint256(rl.borrowChangedInWindow) + amount;
        if (newTotal > maxChange) return false;
        rl.borrowChangedInWindow = uint128(newTotal);
    }
    
    rl.lastOperationTimestamp = uint64(block.timestamp);
    return true;
}
```

### Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `maxSupplyChangePerWindowBps` | uint256 | 3000 | Max 30% supply change per window |
| `maxBorrowChangePerWindowBps` | uint256 | 2000 | Max 20% borrow change per window |
| `rateLimitWindowDuration` | uint64 | 3600 | 1 hour rate limit window |
| `whaleThreshold` | uint256 | 1_000_000e18 | Rate limits apply above $1M |
| `minCrossHubLiquidityBps` | uint256 | 2000 | 20% min Hub liquidity vs position |
| `enforceCrossHubChecks` | bool | true | Enable cross-hub validation |
| `maxConfigAge` | uint256 | 100 | Max blocks before config refresh (100 blocks ~ 20 min) |
| `hardMode` | bool | true | Revert on violation |

### Events

```solidity
event CrossHubLiquidityInsufficient(address indexed user, address indexed hub, uint256 liquidity, uint256 required);
event ReentrancyDetected(address indexed user, uint256 indexed reserveId, string unexpectedChange);
event ConfigStale(address indexed user, uint256 indexed reserveId, uint256 lastRefreshBlock, uint256 currentBlock);
event WhaleRateLimitExceeded(address indexed user, uint256 indexed reserveId, uint256 amount, uint256 maxAllowed);
event PositionStateInconsistent(address indexed user, uint256 indexed reserveId, string reason);
```

## Comparison with ShieldPad's SafeSwapModule

| Aspect | ShieldPad SafeSwapModule | AaveShield PositionGuardModule |
|--------|--------------------------|-------------------------------|
| Rate limiting | Sell-side per wallet per window | Position changes per wallet per window |
| Whale detection | Progressive fee tiers by sell size | Threshold-based ($1M+) |
| Cooldown | Between sells (seconds) | Between operations (window-based) |
| Launch mode | Stricter limits for first N hours | N/A (lending has no "launch") |
| Cross-system | N/A (single pool) | Cross-hub liquidity validation |
| Reentrancy | N/A (hook execution is atomic) | Snapshot-based detection across Hub calls |

## Testing Strategy

1. **Cross-Hub Tests**: Create positions across 2-3 Hubs, drain one Hub, verify detection
2. **Reentrancy Tests**: Mock Hub that calls back into Spoke during draw/remove
3. **Config Staleness Tests**: Change collateral factor, verify detection before refresh
4. **Whale Tests**: Large position changes exceeding rate limits
5. **Window Rotation Tests**: Rate limits reset correctly across window boundaries
6. **Integration Tests**: Full position lifecycle with guard validation
7. **Fuzz Tests**: Random position sizes and operation sequences
