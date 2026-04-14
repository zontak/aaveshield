// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title StorageLib
/// @notice ERC-7201 namespaced storage slot computation for AaveShield modules.
///         Each module uses a unique namespace string to derive a collision-free storage slot.
///         Formula: keccak256(abi.encode(uint256(keccak256(namespace)) - 1)) & ~bytes32(uint256(0xff))
library StorageLib {
    /// @notice Compute ERC-7201 storage slot for a given namespace
    /// @param namespace The unique namespace string (e.g., "aaveshield.module.hubinvariant")
    /// @return s The derived storage slot
    function slot(string memory namespace) internal pure returns (bytes32 s) {
        /// @solidity memory-safe-assembly
        assembly {
            // keccak256(namespace)
            let hash := keccak256(add(namespace, 0x20), mload(namespace))
            // uint256(hash) - 1
            let adjusted := sub(hash, 1)
            // Store adjusted value for second hash
            mstore(0x00, adjusted)
            // keccak256(abi.encode(adjusted)) & ~0xff
            s := and(keccak256(0x00, 0x20), not(0xff))
        }
    }

    /// @notice Compute a sub-slot by hashing a parent slot with a key
    /// @param parentSlot The parent ERC-7201 slot
    /// @param key An additional key to derive a sub-slot
    /// @return The derived sub-slot
    function subSlot(bytes32 parentSlot, bytes32 key) internal pure returns (bytes32) {
        return keccak256(abi.encode(parentSlot, key));
    }

    /// @notice Compute a sub-slot from parent slot and address key
    function subSlot(bytes32 parentSlot, address key) internal pure returns (bytes32) {
        return keccak256(abi.encode(parentSlot, key));
    }

    /// @notice Compute a sub-slot from parent slot and uint256 key
    function subSlot(bytes32 parentSlot, uint256 key) internal pure returns (bytes32) {
        return keccak256(abi.encode(parentSlot, key));
    }
}
