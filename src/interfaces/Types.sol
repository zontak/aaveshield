// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title AaveShield Shared Types
/// @notice Enums, structs, and constants used across the AaveShield framework

// ──────────────────────────────────────────────
// Operation Types
// ──────────────────────────────────────────────

enum OperationType {
    SUPPLY,
    WITHDRAW,
    BORROW,
    REPAY,
    LIQUIDATION,
    FLASH_LOAN,
    CONFIG_UPDATE
}

// ──────────────────────────────────────────────
// Guard Response
// ──────────────────────────────────────────────

/// @notice Result from a module's guard check
/// @param fee Punitive fee in BPS (0 = clean, >0 = suspicious)
/// @param revert_ Whether the module wants to hard-revert
/// @param reason Human-readable reason string
struct GuardResult {
    uint24 fee;
    bool revert_;
    string reason;
}

// ──────────────────────────────────────────────
// Spoke Permissions (Owner → Spoke Admin grants)
// ──────────────────────────────────────────────

/// @notice Permissions that the owner grants to each spoke admin
struct SpokePermissions {
    bool canEnableModules;
    bool canConfigureThresholds;
    bool canToggleHardMode;
    bool canSetCustomFees;
}

// ──────────────────────────────────────────────
// Operation Context (passed to modules)
// ──────────────────────────────────────────────

/// @notice Context passed to modules during before/after hooks
struct OperationContext {
    address spoke;
    address user;
    address caller;
    OperationType opType;
    uint256 reserveId;
    uint256 amount;
    address onBehalfOf;
    bytes extraData;
}

// ──────────────────────────────────────────────
// Constants
// ──────────────────────────────────────────────

uint24 constant MAX_FEE_BPS = 10000; // 100%
uint24 constant DEFAULT_PROTOCOL_FEE_BPS = 5; // 0.05%
uint24 constant DEFAULT_PROTOCOL_SHARE_BPS = 5000; // 50%
uint256 constant WAD = 1e18;
uint256 constant RAY = 1e27;
uint256 constant BPS_BASE = 10000;
uint256 constant SECONDS_PER_HOUR = 3600;
