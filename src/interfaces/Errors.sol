// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// AaveShield Shared Errors

// ──────────────────────────────────────────────
// Access Control
// ──────────────────────────────────────────────

error NotOwner();
error NotSpokeAdmin(address spoke, address caller);
error PermissionDenied(string action);
error SpokeAdminAlreadyClaimed(address spoke, address existingAdmin);

// ──────────────────────────────────────────────
// Router
// ──────────────────────────────────────────────

error Paused();
error SpokePaused(address spoke);
error Reentrancy();
error ZeroAmount();
error ModuleNotRegistered(bytes32 moduleId);
error ModuleAlreadyRegistered(bytes32 moduleId);
error ModuleNotEnabled(address spoke, bytes32 moduleId);
error ModuleAlreadyEnabled(address spoke, bytes32 moduleId);
error DelegateCallFailed(bytes32 moduleId, bytes reason);
error SpokeCallFailed(address spoke, bytes reason);
error InvalidFee(uint24 fee);
error InvalidAddress();
error InvalidModuleId();
error NoFeesToClaim(address token);
error SafeTransferFailed(address token);

// ──────────────────────────────────────────────
// Module Guards
// ──────────────────────────────────────────────

error GuardViolation(bytes32 moduleId, string reason);
error MulticallAtomicFailure(uint256 callIndex, bytes reason);

// ──────────────────────────────────────────────
// Configuration
// ──────────────────────────────────────────────

error InvalidConfig(string param);
error ThresholdOutOfBounds(string param, uint256 value, uint256 min, uint256 max);
