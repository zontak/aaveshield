# Module 2: OracleValidatorModule

## Classification
- **Layer**: Spoke (Lending Markets)
- **Severity Coverage**: CRITICAL + MEDIUM
- **Phase**: Phase 1

## Purpose

The OracleValidatorModule protects Aave V4 Spokes against oracle manipulation, stale price feeds, and flash loan-powered price attacks. Aave V4's `AaveOracle.sol` relies on single-source price feeds with minimal validation — only checking `price > 0`. This module adds staleness detection, deviation thresholds, fallback routing, multi-source cross-validation, and intra-block manipulation detection.

## Security Gaps Addressed

### Gap S1: No Price Staleness Check (CRITICAL)

**Location**: `AaveOracle.sol` line 59 → `_getSourcePrice()` line 84

**The Problem**: `AaveOracle.getReservePrice()` calls `_getSourcePrice()` which validates only `price > 0`. There is:
- No timestamp validation (price could be hours or days old)
- No heartbeat check (Chainlink feeds have defined heartbeat intervals)
- No circuit breaker (no detection of feed failure)
- No fallback if primary feed returns stale data

**Attack Scenario**:
1. Chainlink feed for ETH/USD stops updating (network congestion, feed outage)
2. Last reported price: $3,500 (from 2 hours ago)
3. Actual market price has crashed to $2,800
4. User supplies ETH as collateral at stale $3,500 price
5. User borrows maximum against inflated collateral value
6. When oracle finally updates, user is immediately underwater
7. Protocol absorbs the bad debt as deficit

**Real-World Precedent**: The Mango Markets exploit ($114M, Oct 2022) and multiple Aave V2 oracle incidents demonstrate this exact vector.

**AaveShield Protection**: OracleValidatorModule checks the timestamp of every price feed against a configurable maximum age. Stale prices trigger either a fallback oracle query or a transaction revert.

### Gap S7: Oracle Decimal Mismatch (MEDIUM)

**Location**: `SpokeUtils.sol` lines 47-53, `AaveOracle.sol`

**The Problem**: The `toValue()` function assumes oracle prices are always 8 decimals (`ORACLE_DECIMALS = 8`). There is no validation that the actual `IPriceFeed` source uses 8 decimals. A misconfigured or malicious price feed returning values at different precision would produce incorrect valuations.

Additionally, tokens with 20+ decimals (exotic ERC20s) could overflow the multiplication:
```solidity
amount * price * MathUtils.uncheckedExp(10, WAD_DECIMALS - decimals)
```

**AaveShield Protection**: OracleValidatorModule validates decimal consistency between price feeds and expected oracle decimals, and checks for arithmetic overflow before operations.

### Gap S1 (Extended): Single Price Feed Per Reserve

**The Problem**: Each reserve has exactly ONE price source. If that source is compromised (oracle manipulation, governance attack on Chainlink), there is no secondary validation.

**AaveShield Protection**: OracleValidatorModule supports configuring up to 3 price sources per reserve. The module cross-validates prices across sources and uses median pricing when multiple sources are available.

## Technical Design

### Core Validation Functions

```solidity
/// Validates a price feed before it's used in a Spoke operation
/// Returns: validated price, or reverts if all sources are invalid
function validatePrice(
    uint256 reserveId,
    address asset
) external view returns (uint256 validatedPrice);

/// Checks if a price is stale based on configured heartbeat
function isPriceStale(
    address priceFeed,
    uint256 maxAge
) external view returns (bool stale, uint256 lastUpdate, uint256 age);

/// Detects intra-block price manipulation
/// Compares current price to EMA (Exponential Moving Average)
function detectManipulation(
    uint256 reserveId,
    uint256 currentPrice
) external view returns (bool manipulated, uint256 deviationBps);

/// Validates price across multiple sources
function crossValidatePrice(
    uint256 reserveId
) external view returns (uint256 medianPrice, uint256 maxDeviationBps);
```

### Storage Layout (ERC-7201)

```solidity
/// @custom:storage-location erc7201:aaveshield.module.oraclevalidator
struct OracleValidatorStorage {
    /// Per-reserve oracle configuration
    mapping(uint256 reserveId => OracleConfig) configs;
    /// EMA price tracking per reserve
    mapping(uint256 reserveId => PriceState) priceStates;
    /// Fallback oracle sources
    mapping(uint256 reserveId => address[3]) fallbackSources;
    /// Global settings
    uint256 defaultMaxAge; // default max price age in seconds
    uint256 defaultDeviationThresholdBps; // default max deviation from EMA
    uint256 criticalDeviationBps; // deviation that triggers hard revert
    bool hardMode;
}

struct OracleConfig {
    address primaryFeed;        // Primary Chainlink/oracle feed
    address secondaryFeed;      // Secondary feed for cross-validation
    address tertiaryFeed;       // Tertiary feed (optional)
    uint256 maxAge;             // Maximum acceptable price age (seconds)
    uint256 heartbeat;          // Expected update frequency (seconds)
    uint8 expectedDecimals;     // Expected decimal precision (default: 8)
    uint256 deviationThresholdBps; // Max allowed deviation from EMA (BPS)
    uint256 criticalDeviationBps;  // Deviation that triggers revert (BPS)
    bool enabled;
}

struct PriceState {
    uint256 emaPrice;           // Exponential moving average price
    uint256 lastPrice;          // Last validated price
    uint256 lastTimestamp;      // Timestamp of last validated price
    uint256 lastBlockNumber;    // Block number of last price update
    uint256 blockStartPrice;    // Price at start of current block
    uint256 alphaBps;           // EMA smoothing factor (BPS)
    uint256 windowSeconds;      // EMA time window
}
```

### EMA Price Tracking (Inherited from ShieldPad's OracleShieldModule)

The OracleValidatorModule uses the same EMA algorithm proven in ShieldPad, adapted for lending:

```solidity
/// Time-weighted EMA update
/// If time elapsed > window, the new price gets higher weight (catch-up mechanism)
function updateEMA(
    PriceState storage state,
    uint256 newPrice
) internal {
    uint256 elapsed = block.timestamp - state.lastTimestamp;
    uint256 effectiveAlpha = state.alphaBps;
    
    // Time-weighted alpha: stale EMA catches up faster
    if (elapsed > state.windowSeconds) {
        effectiveAlpha = Math.min(
            state.alphaBps + (elapsed / state.windowSeconds) * (10000 - state.alphaBps),
            10000
        );
    }
    
    state.emaPrice = (newPrice * effectiveAlpha + state.emaPrice * (10000 - effectiveAlpha)) / 10000;
    state.lastPrice = newPrice;
    state.lastTimestamp = block.timestamp;
}
```

### Flash Loan Price Detection

```solidity
/// Detect intra-block price manipulation (flash loan pattern)
/// If price at start of block differs significantly from current price,
/// someone is manipulating within the block
function detectIntraBlockManipulation(
    uint256 reserveId,
    uint256 currentPrice
) internal view returns (bool detected, uint256 deviationBps) {
    PriceState storage state = _storage().priceStates[reserveId];
    
    // New block: record start price
    if (block.number != state.lastBlockNumber) {
        return (false, 0);
    }
    
    // Same block: compare to block start price
    uint256 startPrice = state.blockStartPrice;
    if (startPrice == 0) return (false, 0);
    
    if (currentPrice > startPrice) {
        deviationBps = ((currentPrice - startPrice) * 10000) / startPrice;
    } else {
        deviationBps = ((startPrice - currentPrice) * 10000) / startPrice;
    }
    
    detected = deviationBps > _storage().configs[reserveId].criticalDeviationBps;
}
```

### Staleness Detection

```solidity
struct StalenessResult {
    bool isStale;
    uint256 age;
    uint256 maxAge;
    uint256 lastUpdate;
    address feed;
}

/// Check price feed staleness using Chainlink's latestRoundData
function checkStaleness(
    address priceFeed,
    uint256 maxAge
) internal view returns (StalenessResult memory result) {
    result.feed = priceFeed;
    result.maxAge = maxAge;
    
    try IPriceFeed(priceFeed).latestRoundData() returns (
        uint80 roundId,
        int256 price,
        uint256 startedAt,
        uint256 updatedAt,
        uint80 answeredInRound
    ) {
        result.lastUpdate = updatedAt;
        result.age = block.timestamp - updatedAt;
        result.isStale = result.age > maxAge;
        
        // Additional checks:
        // - Price must be positive
        // - answeredInRound must be >= roundId (not a stale round)
        // - startedAt must be > 0 (round has started)
        if (price <= 0 || answeredInRound < roundId || startedAt == 0) {
            result.isStale = true;
        }
    } catch {
        // Feed call failed entirely
        result.isStale = true;
        result.age = type(uint256).max;
    }
}
```

### Multi-Source Cross-Validation

```solidity
/// Cross-validate price across multiple oracle sources
/// Uses median of available sources
function crossValidate(
    uint256 reserveId
) internal view returns (uint256 medianPrice, uint256 maxDeviation) {
    OracleConfig storage config = _storage().configs[reserveId];
    address[3] storage sources = _storage().fallbackSources[reserveId];
    
    uint256[] memory prices = new uint256[](3);
    uint256 validCount = 0;
    
    // Collect valid prices from all sources
    for (uint256 i = 0; i < 3; i++) {
        address source = i == 0 ? config.primaryFeed : sources[i];
        if (source == address(0)) continue;
        
        StalenessResult memory result = checkStaleness(source, config.maxAge);
        if (!result.isStale) {
            prices[validCount] = _getPrice(source);
            validCount++;
        }
    }
    
    require(validCount > 0, "AllOracleSourcesStale");
    
    // Sort and take median
    medianPrice = _median(prices, validCount);
    
    // Calculate max deviation across valid sources
    for (uint256 i = 0; i < validCount; i++) {
        uint256 dev = _deviationBps(prices[i], medianPrice);
        if (dev > maxDeviation) maxDeviation = dev;
    }
}
```

### Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `defaultMaxAge` | uint256 | 3600 | Default max price age (1 hour) |
| `heartbeat` | uint256 | 3600 | Expected Chainlink heartbeat per feed |
| `expectedDecimals` | uint8 | 8 | Expected price decimal precision |
| `deviationThresholdBps` | uint256 | 500 | Max EMA deviation before warning (5%) |
| `criticalDeviationBps` | uint256 | 1500 | Max EMA deviation before revert (15%) |
| `alphaBps` | uint256 | 500 | EMA smoothing factor (5%) |
| `windowSeconds` | uint256 | 3600 | EMA time window (1 hour) |
| `hardMode` | bool | true | Revert on critical violation |

### Events

```solidity
event PriceStale(uint256 indexed reserveId, address feed, uint256 age, uint256 maxAge);
event PriceDeviationDetected(uint256 indexed reserveId, uint256 currentPrice, uint256 emaPrice, uint256 deviationBps);
event FlashLoanPriceManipulation(uint256 indexed reserveId, uint256 blockStartPrice, uint256 currentPrice, uint256 deviationBps);
event OracleFallbackUsed(uint256 indexed reserveId, address primaryFeed, address fallbackFeed);
event CrossValidationFailed(uint256 indexed reserveId, uint256 maxDeviationBps);
event DecimalMismatchDetected(uint256 indexed reserveId, uint8 expected, uint8 actual);
```

## Comparison with ShieldPad's OracleShieldModule

| Aspect | ShieldPad OracleShieldModule | AaveShield OracleValidatorModule |
|--------|------------------------------|----------------------------------|
| EMA tracking | sqrtPriceX96 from pool | USD price from Chainlink |
| Deviation detection | Against pool price EMA | Against oracle price EMA |
| Flash loan detection | Block start price vs current | Block start price vs current |
| Multi-source | Single source (pool) | Up to 3 oracle sources |
| Staleness | N/A (pool always fresh) | Full Chainlink staleness check |
| Decimal validation | N/A | Feed decimal verification |
| Response modes | Soft (fee) / Hard (revert) | Soft (event) / Hard (revert) |

## Testing Strategy

1. **Staleness Tests**: Mock Chainlink feeds returning stale timestamps
2. **Deviation Tests**: Feed prices deviating 1%, 5%, 15%, 50% from EMA
3. **Flash Loan Tests**: Two price reads in same block with large deviation
4. **Fallback Tests**: Primary feed fails, secondary provides valid price
5. **Cross-Validation Tests**: Three feeds with one outlier
6. **Decimal Tests**: Feeds returning 6, 8, 18 decimal prices
7. **Fuzz Tests**: Random price sequences to verify EMA convergence
8. **Integration Tests**: Full Spoke supply/borrow with oracle validation
