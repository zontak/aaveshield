// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IHubReader} from "../../src/interfaces/IHubReader.sol";

/// @title MockHub — Configurable Hub state for testing
contract MockHub is IHubReader {
    mapping(uint256 => Asset) public assets;
    mapping(address => SpokeData) public spokeDatas;
    uint256 public assetCount;
    mapping(uint256 => uint256) public assetLiquidities;

    function setAsset(uint256 assetId, Asset memory asset) external {
        assets[assetId] = asset;
        if (assetId >= assetCount) assetCount = assetId + 1;
    }

    function setSpokeData(address spoke, SpokeData memory data) external {
        spokeDatas[spoke] = data;
    }

    function setAssetLiquidity(uint256 assetId, uint256 liquidity) external {
        assetLiquidities[assetId] = liquidity;
    }

    // IHubReader implementation
    function getAsset(uint256 assetId) external view override returns (Asset memory) {
        return assets[assetId];
    }

    function getAssetCount() external view override returns (uint256) {
        return assetCount;
    }

    function getSpokeData(address spoke) external view override returns (SpokeData memory) {
        return spokeDatas[spoke];
    }

    function getAssetLiquidity(uint256 assetId) external view override returns (uint256) {
        return assetLiquidities[assetId];
    }

    function getAssetTotalShares(uint256 assetId) external view override returns (uint256) {
        return assets[assetId].totalShares;
    }

    function getAssetDeficit(uint256 assetId) external view override returns (uint256) {
        return assets[assetId].deficit;
    }

    function getAssetUnderlying(uint256 assetId) external view override returns (address) {
        return assets[assetId].underlying;
    }
}
