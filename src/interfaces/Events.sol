// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {OperationType, SpokePermissions} from "./Types.sol";

/// AaveShield Shared Events

// ──────────────────────────────────────────────
// Router Events
// ──────────────────────────────────────────────

event ModuleRegistered(bytes32 indexed moduleId, address implementation);
event ModuleUpgraded(bytes32 indexed moduleId, address oldImpl, address newImpl);
event ModuleDeprecated(bytes32 indexed moduleId);
event ModuleEnabled(address indexed spoke, bytes32 indexed moduleId);
event ModuleDisabled(address indexed spoke, bytes32 indexed moduleId);

// ──────────────────────────────────────────────
// Fee Events
// ──────────────────────────────────────────────

event ProtocolFeeUpdated(uint24 oldFee, uint24 newFee);
event ProtocolShareUpdated(uint24 oldShare, uint24 newShare);
event TreasuryUpdated(address oldTreasury, address newTreasury);
event FeeCollected(address indexed token, uint256 protocolAmount, uint256 reserveAmount);
event FeesClaimed(address indexed token, address indexed treasury, uint256 amount);

// ──────────────────────────────────────────────
// Access Control Events
// ──────────────────────────────────────────────

event OwnershipTransferred(address indexed oldOwner, address indexed newOwner);
event SpokeAdminClaimed(address indexed spoke, address indexed admin);
event SpokeAdminTransferred(address indexed spoke, address indexed oldAdmin, address indexed newAdmin);
event SpokePermissionsUpdated(address indexed spoke, SpokePermissions permissions);

// ──────────────────────────────────────────────
// Emergency Events
// ──────────────────────────────────────────────

event GlobalPaused(address indexed by);
event GlobalUnpaused(address indexed by);
event SpokePausedEvent(address indexed spoke, address indexed by);
event SpokeUnpausedEvent(address indexed spoke, address indexed by);

// ──────────────────────────────────────────────
// Operation Events
// ──────────────────────────────────────────────

event OperationGuarded(
    address indexed spoke,
    address indexed user,
    OperationType opType,
    uint256 amount,
    uint24 maxGuardFee,
    bytes32 triggeredModule
);
