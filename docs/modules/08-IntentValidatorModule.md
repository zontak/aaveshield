# Module 8: IntentValidatorModule

## Classification
- **Layer**: Interface (Position Manager)
- **Severity Coverage**: CRITICAL + HIGH + MEDIUM
- **Phase**: Phase 4

## Purpose

The IntentValidatorModule protects the Aave V4 Position Manager layer against signature replay attacks, intent manipulation, non-atomic multicall failures, and approval abuse. Aave V4 introduces an EIP-712 signature-based intent system that allows gasless operations via `SignatureGateway`, delegated position management via `TakerPositionManager` and `GiverPositionManager`, and config delegation via `ConfigPositionManager`. This module validates the integrity and safety of these operations.

## Security Gaps Addressed

### Gap PM1: Cross-Chain Signature Replay (CRITICAL)

**Location**: `IntentConsumer.sol` — `_domainSeparator()` from EIP712

**The Problem**: Aave V4 is deployed on multiple chains (Ethereum, Arbitrum, Base, etc.). The EIP-712 domain separator includes chain ID, but if deployment configurations are identical across chains (same contract addresses via CREATE2, same domain name/version), signatures could potentially be replayed.

The specific risk: `SignatureGateway` deployed at the same address on two chains with identical domain name/version would accept the same signed intent on both chains.

**Attack Scenario**:
1. User signs intent to supply 1,000 USDC on Ethereum via `SignatureGateway`
2. Attacker captures the signed intent (broadcast in mempool or relayed)
3. Attacker replays the same signature on Arbitrum's `SignatureGateway`
4. If addresses match and domain separator is identical, the replay succeeds
5. User's USDC is supplied on BOTH chains (double-spend of authorization)

**AaveShield Protection**: IntentValidatorModule validates that signed intents include chain-specific binding and maintains a cross-chain intent registry that tracks consumed nonces across chains (via oracle or bridge-based verification).

### Gap PM4: No User Identity Re-validation at Position Manager (CRITICAL)

**Location**: All `*OnBehalfOf()` functions in TakerPositionManager and GiverPositionManager

**The Problem**: Position managers call Spoke functions like `withdraw(reserveId, amount, onBehalfOf)` without independently verifying that the caller (`msg.sender`) is an approved position manager for `onBehalfOf` at the Spoke level. They rely entirely on the Spoke to enforce this.

```solidity
// TakerPositionManager.withdrawOnBehalfOf:
(uint256 withdrawnShares, uint256 withdrawnAmount) = 
    ISpoke(spoke).withdraw(reserveId, amount, onBehalfOf);
// ^^ No check that msg.sender is approved for onBehalfOf at this Spoke!
```

If a Spoke implementation has a bug or a custom Spoke doesn't properly validate the `onBehalfOf` parameter, any registered position manager can act on any user's behalf.

**AaveShield Protection**: IntentValidatorModule adds a verification layer that checks Spoke-level approval before forwarding operations.

### Gap PM3: Multicall Intent Non-Atomicity (HIGH)

**Location**: `SignatureGateway`, `TakerPositionManager`, `ConfigPositionManager` — all enable `multicall()`

**The Problem**: When multiple intents are batched via `multicall()`, each intent executes independently. If intent #2 fails after intent #1 succeeds, intent #1 is NOT rolled back. Each intent consumes its own nonce, making partial failures irreversible.

**Attack Scenario**:
1. User signs two intents: (a) supply 10,000 USDC, (b) borrow 8,000 DAI
2. Relayer submits both via multicall
3. Supply succeeds (nonce consumed, tokens transferred)
4. Borrow fails (e.g., health factor check, reserve paused)
5. User has 10,000 USDC supplied but no borrowed DAI
6. User's funds are stuck until they submit a new transaction to either borrow or withdraw

**AaveShield Protection**: IntentValidatorModule provides an atomic multicall wrapper that reverts ALL operations if any single intent fails, preserving all-or-nothing semantics.

### Gap PM5: Reentrancy in TakerPositionManager Allowance Updates (HIGH)

**Location**: `TakerPositionManager.withdrawOnBehalfOf()`, `borrowOnBehalfOf()`

**The Problem**: Allowances are updated AFTER Spoke calls (violating checks-effects-interactions):
```solidity
// 1. Read current allowance
// 2. Call Spoke (EXTERNAL CALL - could trigger callback)
(uint256 withdrawnShares, uint256 withdrawnAmount) = ISpoke(spoke).withdraw(...);
// 3. Update allowance AFTER external call
_updateWithdrawAllowance(..., currentAllowance.zeroFloorSub(actualDecrease));
```

If the Spoke triggers any callback (via token hooks, price feed callbacks, etc.), the allowance state is stale during the callback.

**AaveShield Protection**: IntentValidatorModule snapshots and validates allowance state around external calls.

### Gap PM9: ConfigPermissionManager Global Permission Reset (MEDIUM)

**Location**: `ConfigPositionManager.renounceGlobalPermission()`

**The Problem**: Calling `renounceGlobalPermission()` sets ALL permissions to false (bitmap `0x00`). If a user had granular permissions (`canSetUsingAsCollateral=true, canUpdateUserRiskPremium=false`), calling renounce wipes BOTH — the user loses permissions they intended to keep.

**AaveShield Protection**: IntentValidatorModule validates permission state before renounce operations and warns/blocks if granular permissions would be lost.

## Technical Design

### Core Functions

```solidity
/// Validate a signed intent before execution
function validateIntent(
    address signer,
    bytes32 intentHash,
    uint256 chainId,
    uint256 nonce,
    uint256 deadline,
    bytes calldata signature
) external returns (bool valid, string memory reason);

/// Wrap multicall for atomic execution
function atomicMulticall(
    address target,
    bytes[] calldata calls
) external returns (bytes[] memory results);

/// Validate position manager approval
function validatePositionManagerApproval(
    address spoke,
    address positionManager,
    address onBehalfOf
) external view returns (bool approved);

/// Validate allowance state around external calls
function validateAllowanceConsistency(
    address positionManager,
    address owner,
    address spender,
    uint256 expectedAllowance
) external view returns (bool consistent);

/// Validate permission state before renounce
function validatePermissionRenounce(
    address configManager,
    address user,
    address delegatee
) external view returns (bool safe, string memory warning);
```

### Storage Layout (ERC-7201)

```solidity
/// @custom:storage-location erc7201:aaveshield.module.intentvalidator
struct IntentValidatorStorage {
    /// Cross-chain intent tracking
    mapping(bytes32 intentHash => IntentRecord) intentRecords;
    /// Per-signer nonce tracking (shadow of on-chain nonces)
    mapping(address signer => mapping(uint192 key => uint64 lastNonce)) nonceTracker;
    /// Allowance snapshots for consistency checking
    mapping(bytes32 => AllowanceSnapshot) allowanceSnapshots; // key: keccak256(pm, owner, spender)
    /// Permission state cache
    mapping(bytes32 => PermissionState) permissionCache; // key: keccak256(configMgr, user, delegatee)
    /// Configuration
    IntentValidatorConfig config;
}

struct IntentRecord {
    uint256 chainId;       // Chain where intent was consumed
    uint256 blockNumber;   // Block where consumed
    address signer;        // Who signed
    bool consumed;         // Whether intent has been used
}

struct AllowanceSnapshot {
    uint256 withdrawAllowance;
    uint256 borrowAllowance;
    uint256 blockNumber;
    bool active;
}

struct PermissionState {
    bool canSetUsingAsCollateral;
    bool canUpdateUserRiskPremium;
    bool canUpdateUserDynamicConfig;
    bool hasGlobalPermission;
    uint256 lastUpdateBlock;
}

struct IntentValidatorConfig {
    /// Enable cross-chain replay detection
    bool detectCrossChainReplay;
    /// Enable atomic multicall wrapper
    bool enforceAtomicMulticall;
    /// Enable approval validation
    bool validateApprovals;
    /// Enable allowance consistency checks
    bool checkAllowanceConsistency;
    /// Enable permission renounce validation
    bool validatePermissionRenounce;
    /// Maximum deadline in the future (seconds)
    uint256 maxDeadlineFromNow;
    /// Hard mode
    bool hardMode;
}
```

### Cross-Chain Replay Prevention

```solidity
/// Validate intent against cross-chain replay
function _validateCrossChain(
    bytes32 intentHash,
    uint256 chainId,
    address signer,
    uint192 nonceKey,
    uint64 nonce
) internal returns (bool valid, string memory reason) {
    IntentRecord storage record = _storage().intentRecords[intentHash];
    
    // Check if this exact intent hash was already consumed (any chain)
    if (record.consumed) {
        if (record.chainId != chainId) {
            return (false, "CrossChainReplay");
        }
        return (false, "IntentAlreadyConsumed");
    }
    
    // Validate nonce is sequential
    uint64 expectedNonce = _storage().nonceTracker[signer][nonceKey];
    if (nonce != expectedNonce) {
        return (false, "NonceOutOfSequence");
    }
    
    // Record intent consumption
    record.chainId = chainId;
    record.blockNumber = block.number;
    record.signer = signer;
    record.consumed = true;
    _storage().nonceTracker[signer][nonceKey] = nonce + 1;
    
    return (true, "");
}
```

### Atomic Multicall Wrapper

```solidity
/// Execute multiple calls atomically (all-or-nothing)
/// If ANY call fails, ALL changes are reverted
function atomicMulticall(
    address target,
    bytes[] calldata calls
) external returns (bytes[] memory results) {
    results = new bytes[](calls.length);
    
    // Use try/catch around each call to detect failures
    // But wrap everything in a single context so revert rolls back all
    for (uint256 i = 0; i < calls.length; i++) {
        (bool success, bytes memory result) = target.call(calls[i]);
        
        if (!success) {
            // Revert with information about which call failed
            revert MulticallAtomicFailure(i, result);
        }
        
        results[i] = result;
    }
}

error MulticallAtomicFailure(uint256 callIndex, bytes reason);
```

### Approval Validation

```solidity
/// Verify that position manager is approved at the Spoke level
function _validateApproval(
    address spoke,
    address positionManager,
    address onBehalfOf
) internal view returns (bool) {
    // Query Spoke for position manager approval
    try ISpoke(spoke).isApprovedPositionManager(onBehalfOf, positionManager) returns (bool approved) {
        return approved;
    } catch {
        // If Spoke doesn't implement the check, flag as potentially unsafe
        return false;
    }
}
```

### Permission State Validation

```solidity
/// Check if permission renounce would lose granular permissions
function _validateRenounce(
    address configManager,
    address user,
    address delegatee
) internal view returns (bool safe, string memory warning) {
    bytes32 key = keccak256(abi.encode(configManager, user, delegatee));
    PermissionState storage state = _storage().permissionCache[key];
    
    // Check if user has granular permissions that would be lost
    uint8 granularCount = 0;
    if (state.canSetUsingAsCollateral) granularCount++;
    if (state.canUpdateUserRiskPremium) granularCount++;
    if (state.canUpdateUserDynamicConfig) granularCount++;
    
    if (granularCount > 0 && !state.hasGlobalPermission) {
        return (false, "RenounceWouldLoseGranularPermissions");
    }
    
    if (state.hasGlobalPermission && granularCount > 0) {
        return (true, "GlobalRenounceWillClearAllGranularPermissions");
    }
    
    return (true, "");
}
```

### Configuration Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `detectCrossChainReplay` | bool | true | Enable cross-chain replay detection |
| `enforceAtomicMulticall` | bool | true | Require all multicall intents to succeed |
| `validateApprovals` | bool | true | Verify PM approval at Spoke level |
| `checkAllowanceConsistency` | bool | true | Snapshot & verify allowances |
| `validatePermissionRenounce` | bool | true | Warn on granular permission loss |
| `maxDeadlineFromNow` | uint256 | 86400 | Max intent deadline (24 hours) |
| `hardMode` | bool | true | Revert on violation |

### Events

```solidity
event CrossChainReplayBlocked(bytes32 indexed intentHash, address indexed signer, uint256 originalChainId, uint256 replayChainId);
event IntentValidationFailed(address indexed signer, bytes32 intentHash, string reason);
event AtomicMulticallFailed(address indexed caller, uint256 failedCallIndex, bytes reason);
event ApprovalMissing(address indexed spoke, address indexed positionManager, address indexed onBehalfOf);
event AllowanceInconsistency(address indexed positionManager, address indexed owner, uint256 expectedAllowance, uint256 actualAllowance);
event PermissionRenounceWarning(address indexed user, address indexed delegatee, string warning);
event DeadlineTooFar(address indexed signer, uint256 deadline, uint256 maxAllowed);
```

## Comparison with ShieldPad Modules

The IntentValidatorModule has no direct ShieldPad equivalent — it's a new module type specific to lending protocol position management. However, it shares design patterns:

| Pattern | ShieldPad Source | AaveShield Application |
|---------|-----------------|------------------------|
| Block-state tracking | SandwichGuardModule | Cross-chain nonce tracking |
| Configuration validation | All modules (config checks) | Permission state validation |
| Revert boundary design | All modules (hardBlock modes) | Atomic multicall wrapper |
| ERC-7201 storage | All modules | Intent records & snapshots |

## Testing Strategy

1. **Replay Tests**: Sign intent on chain A, attempt replay on chain B (fork both)
2. **Nonce Tests**: Out-of-sequence nonces, reused nonces, key collision
3. **Atomic Multicall Tests**: 3-intent batch where intent #2 fails
4. **Approval Tests**: Call `withdrawOnBehalfOf` without Spoke-level approval
5. **Allowance Tests**: Simulate reentrancy that changes allowance during Spoke call
6. **Permission Tests**: Renounce global permission with active granular permissions
7. **Deadline Tests**: Intents with deadline > 24 hours in future
8. **Integration Tests**: Full signature-based supply/borrow/withdraw lifecycle
