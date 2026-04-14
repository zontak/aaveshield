// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title ISpokeReader
/// @notice Minimal read interface for Aave V4 Spoke. Avoids importing the full Aave V4 dependency chain.
interface ISpokeReader {
    /// @notice Reserve configuration
    struct ReserveConfig {
        uint256 reserveId;
        address hub;
        uint256 assetId;
        bool isActive;
        bool isFrozen;
        bool borrowingEnabled;
        uint16 liquidationThreshold;
        uint16 liquidationBonus;
        uint16 ltv;
    }

    /// @notice User position in a reserve
    struct UserPosition {
        uint256 supplyShares;
        uint256 borrowShares;
        bool usingAsCollateral;
    }

    /// @notice User account data aggregated across all reserves
    struct UserAccountData {
        uint256 totalCollateralBase;
        uint256 totalDebtBase;
        uint256 availableBorrowsBase;
        uint256 currentLiquidationThreshold;
        uint256 ltv;
        uint256 healthFactor;
    }

    // ──────────────────────────────────────────
    // View Functions
    // ──────────────────────────────────────────

    function getReserveConfig(uint256 reserveId) external view returns (ReserveConfig memory);
    function getUserPosition(address user, uint256 reserveId) external view returns (UserPosition memory);
    function getUserAccountData(address user) external view returns (UserAccountData memory);
    function getReserveCount() external view returns (uint256);
    function getHub() external view returns (address);

    // ──────────────────────────────────────────
    // Position Manager Functions (called by router)
    // ──────────────────────────────────────────

    function supply(uint256 reserveId, uint256 amount, address onBehalfOf) external returns (uint256 shares, uint256 supplied);
    function withdraw(uint256 reserveId, uint256 amount, address onBehalfOf) external returns (uint256 shares, uint256 withdrawn);
    function borrow(uint256 reserveId, uint256 amount, address onBehalfOf) external returns (uint256 shares, uint256 borrowed);
    function repay(uint256 reserveId, uint256 amount, address onBehalfOf) external returns (uint256 shares, uint256 repaid);
    function liquidate(uint256 reserveId, uint256 amount, address borrower) external returns (uint256 collateralSeized, uint256 debtRepaid);

    function isApprovedPositionManager(address user, address positionManager) external view returns (bool);
}
