// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {OperationContext, GuardResult} from "./Types.sol";

/// @title IAaveShieldModule
/// @notice Interface that all AaveShield security modules must implement.
///         Modules execute via delegatecall in the router's storage context.
///         Each module uses ERC-7201 namespaced storage to avoid collisions.
interface IAaveShieldModule {
    /// @notice Unique identifier for this module
    function moduleId() external pure returns (bytes32);

    /// @notice Human-readable module name
    function moduleName() external pure returns (string memory);

    /// @notice Module version string
    function moduleVersion() external pure returns (string memory);

    /// @notice Called before the Spoke operation executes
    /// @param ctx Operation context (spoke, user, opType, amount, etc.)
    /// @return result Guard check result (fee, revert, reason)
    function onBeforeOperation(OperationContext calldata ctx) external returns (GuardResult memory result);

    /// @notice Called after the Spoke operation completes
    /// @param ctx Operation context
    /// @param returnData Raw return data from the Spoke call
    function onAfterOperation(OperationContext calldata ctx, bytes calldata returnData) external;

    /// @notice Configure module parameters for a specific spoke
    /// @param spoke The spoke address to configure for
    /// @param data ABI-encoded configuration data (module-specific)
    function configure(address spoke, bytes calldata data) external;

    /// @notice Get the current configuration for a spoke
    /// @param spoke The spoke address
    /// @return data ABI-encoded current configuration
    function getConfig(address spoke) external view returns (bytes memory data);
}
