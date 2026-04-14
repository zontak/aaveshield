// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SpokePermissions} from "./Types.sol";

/// @title IAaveShieldRouter
/// @notice Public interface for the AaveShield Router — module dispatch, fee engine, access control
interface IAaveShieldRouter {
    // ──────────────────────────────────────────
    // User Operations (Position Manager wrapper)
    // ──────────────────────────────────────────

    function supply(address spoke, uint256 reserveId, uint256 amount, address onBehalfOf) external returns (uint256 shares, uint256 supplied);
    function withdraw(address spoke, uint256 reserveId, uint256 amount, address onBehalfOf) external returns (uint256 shares, uint256 withdrawn);
    function borrow(address spoke, uint256 reserveId, uint256 amount, address onBehalfOf) external returns (uint256 shares, uint256 borrowed);
    function repay(address spoke, uint256 reserveId, uint256 amount, address onBehalfOf) external returns (uint256 shares, uint256 repaid);
    function liquidate(address spoke, uint256 reserveId, uint256 amount, address borrower) external returns (uint256 collateralSeized, uint256 debtRepaid);

    // ──────────────────────────────────────────
    // Owner: Revenue Management
    // ──────────────────────────────────────────

    function setProtocolFee(uint24 feeBps) external;
    function setProtocolShare(uint24 shareBps) external;
    function setTreasury(address treasury) external;
    function claimFees(address token) external;

    // ──────────────────────────────────────────
    // Owner: Module Lifecycle
    // ──────────────────────────────────────────

    function registerModule(address implementation) external;
    function upgradeModule(bytes32 moduleId, address newImplementation) external;
    function deprecateModule(bytes32 moduleId) external;

    // ──────────────────────────────────────────
    // Owner: Spoke Admin Permissions
    // ──────────────────────────────────────────

    function setSpokeAdminPermissions(address spoke, SpokePermissions calldata perms) external;
    function transferOwnership(address newOwner) external;

    // ──────────────────────────────────────────
    // Owner: Emergency
    // ──────────────────────────────────────────

    function emergencyPauseAll() external;
    function emergencyPauseSpoke(address spoke) external;
    function unpauseAll() external;
    function unpauseSpoke(address spoke) external;

    // ──────────────────────────────────────────
    // Spoke Admin: Module Selection
    // ──────────────────────────────────────────

    function assignSpokeAdmin(address spoke, address admin) external;
    function claimSpokeAdmin(address spoke) external;
    function enableModule(address spoke, bytes32 moduleId) external;
    function disableModule(address spoke, bytes32 moduleId) external;
    function configureModule(address spoke, bytes32 moduleId, bytes calldata config) external;
    function setModuleHardMode(address spoke, bytes32 moduleId, bool hard) external;

    // ──────────────────────────────────────────
    // View Functions
    // ──────────────────────────────────────────

    function owner() external view returns (address);
    function treasury() external view returns (address);
    function protocolFeeBps() external view returns (uint24);
    function protocolShareBps() external view returns (uint24);
    function paused() external view returns (bool);
    function getModuleImplementation(bytes32 moduleId) external view returns (address);
    function getRegisteredModules() external view returns (bytes32[] memory);
    function getSpokeState(address spoke) external view returns (address admin, bool spokePaused, bytes32[] memory enabledModules, SpokePermissions memory permissions);
    function isModuleEnabled(address spoke, bytes32 moduleId) external view returns (bool);
    function getHardMode(address spoke, bytes32 moduleId) external view returns (bool);
    function getAccumulatedFees(address token) external view returns (uint256);
}
