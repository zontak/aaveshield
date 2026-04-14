// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IOracleReader
/// @notice Minimal read interface for Aave V4 Oracle layer.
interface IOracleReader {
    /// @notice Price source info
    struct PriceSource {
        address feed;
        uint8 decimals;
        string description;
    }

    /// @notice Get current price for a reserve's underlying asset (in base currency units)
    function getReservePrice(uint256 reserveId) external view returns (uint256 price);

    /// @notice Get prices for multiple reserves
    function getReservesPrices(uint256[] calldata reserveIds) external view returns (uint256[] memory prices);

    /// @notice Get the price source configuration for a reserve
    function getReserveSource(uint256 reserveId) external view returns (PriceSource memory);

    /// @notice Get the base currency unit (e.g., 1e8 for USD with 8 decimals)
    function BASE_CURRENCY_UNIT() external view returns (uint256);
}
