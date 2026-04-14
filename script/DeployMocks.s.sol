// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {IHubReader} from "../src/interfaces/IHubReader.sol";
import {ISpokeReader} from "../src/interfaces/ISpokeReader.sol";
import {MockHub} from "../test/helpers/MockHub.sol";
import {MockSpoke} from "../test/helpers/MockSpoke.sol";
import {MockOracle} from "../test/helpers/MockOracle.sol";

/// @title DeployMocks
/// @notice Deploys mock Aave V4 contracts (Hub, Spoke, Oracle) on Sepolia for AaveShield demo.
///         Run this BEFORE DeployAaveShield.s.sol and ConfigureModules.s.sol.
///
/// Usage:
///   source .env
///   forge script script/DeployMocks.s.sol \
///     --rpc-url $SEPOLIA_RPC_URL \
///     --private-key $PRIVATE_KEY \
///     --broadcast -vvvv
contract DeployMocks is Script {
    function run() external {
        vm.startBroadcast();

        // ── Deploy Mock Hub ──
        MockHub hub = new MockHub();
        console.log("MockHub:", address(hub));

        // Configure 3 assets: WETH, USDC, WBTC
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000e18,
            totalLiquidity: 100_000e18,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 500_000e18,
            lastUpdateTimestamp: uint40(block.timestamp),
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAA01),  // placeholder WETH
            active: true
        }));
        hub.setAssetLiquidity(0, 100_000e18);

        hub.setAsset(1, IHubReader.Asset({
            totalShares: 10_000_000e6,
            totalLiquidity: 20_000_000e6,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 100_000_000e6,
            lastUpdateTimestamp: uint40(block.timestamp),
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAA02),  // placeholder USDC
            active: true
        }));
        hub.setAssetLiquidity(1, 20_000_000e6);

        hub.setAsset(2, IHubReader.Asset({
            totalShares: 2_000e8,
            totalLiquidity: 4_000e8,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 20_000e8,
            lastUpdateTimestamp: uint40(block.timestamp),
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAA03),  // placeholder WBTC
            active: true
        }));
        hub.setAssetLiquidity(2, 4_000e8);

        // ── Deploy Mock Spoke ──
        MockSpoke spoke = new MockSpoke();
        console.log("MockSpoke:", address(spoke));

        spoke.setHub(address(hub));
        spoke.setReserveCount(3);

        // Register spoke in hub
        hub.setSpokeData(address(spoke), IHubReader.SpokeData({
            isRegistered: true,
            isHalted: false,
            assetId: 0
        }));

        // Configure reserve configs
        spoke.setReserveConfig(0, ISpokeReader.ReserveConfig({
            reserveId: 0,
            hub: address(hub),
            assetId: 0,
            isActive: true,
            isFrozen: false,
            borrowingEnabled: true,
            liquidationThreshold: 8250,
            liquidationBonus: 10500,
            ltv: 8000
        }));

        spoke.setReserveConfig(1, ISpokeReader.ReserveConfig({
            reserveId: 1,
            hub: address(hub),
            assetId: 1,
            isActive: true,
            isFrozen: false,
            borrowingEnabled: true,
            liquidationThreshold: 8500,
            liquidationBonus: 10400,
            ltv: 8000
        }));

        spoke.setReserveConfig(2, ISpokeReader.ReserveConfig({
            reserveId: 2,
            hub: address(hub),
            assetId: 2,
            isActive: true,
            isFrozen: false,
            borrowingEnabled: true,
            liquidationThreshold: 7500,
            liquidationBonus: 11000,
            ltv: 7000
        }));

        // ── Deploy Mock Oracle ──
        MockOracle oracle = new MockOracle();
        console.log("MockOracle:", address(oracle));

        // Set realistic prices (8 decimals)
        oracle.setPrice(0, 3_200e8);      // ETH = $3,200
        oracle.setPrice(1, 1e8);           // USDC = $1.00
        oracle.setPrice(2, 84_000e8);      // BTC = $84,000

        vm.stopBroadcast();

        // Print summary for ConfigureModules.s.sol
        console.log("");
        console.log("=== Copy these for ConfigureModules ===");
        console.log("HUB=%s", address(hub));
        console.log("SPOKE=%s", address(spoke));
        console.log("ORACLE=%s", address(oracle));
    }
}
