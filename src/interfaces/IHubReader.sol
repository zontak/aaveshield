// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IHubReader
/// @notice Minimal read interface for Aave V4 Hub. Avoids importing the full Aave V4 dependency chain.
///         Struct layouts match Aave V4 Hub storage as of mainnet launch (March 30, 2026).
interface IHubReader {
    /// @notice Hub asset state (matches HubStorage.Asset)
    struct Asset {
        uint128 totalShares;
        uint128 totalLiquidity;
        int256 premiumOffset;
        int256 premiumSharesDelta;
        uint128 deficit;
        uint128 cap;
        uint40 lastUpdateTimestamp;
        uint216 drawnIndex;
        uint216 unbackedIndex;
        address interestRateStrategy;
        address underlying;
        bool active;
    }

    /// @notice Spoke registration data in Hub
    struct SpokeData {
        bool isRegistered;
        bool isHalted;
        uint256 assetId;
    }

    /// @notice Premium delta reported by spokes
    struct PremiumDelta {
        int256 sharesDelta;
        int256 offsetRayDelta;
    }

    // ──────────────────────────────────────────
    // View Functions
    // ──────────────────────────────────────────

    function getAsset(uint256 assetId) external view returns (Asset memory);
    function getAssetCount() external view returns (uint256);
    function getSpokeData(address spoke) external view returns (SpokeData memory);
    function getAssetLiquidity(uint256 assetId) external view returns (uint256);
    function getAssetTotalShares(uint256 assetId) external view returns (uint256);
    function getAssetDeficit(uint256 assetId) external view returns (uint256);
    function getAssetUnderlying(uint256 assetId) external view returns (address);
}
