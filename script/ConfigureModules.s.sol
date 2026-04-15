// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Script.sol";
import {AaveShieldRouter} from "../src/AaveShieldRouter.sol";
import {HubInvariantModule} from "../src/modules/HubInvariantModule.sol";
import {OracleValidatorModule} from "../src/modules/OracleValidatorModule.sol";
import {LiquidationGuardModule} from "../src/modules/LiquidationGuardModule.sol";
import {FlashLoanShieldModule} from "../src/modules/FlashLoanShieldModule.sol";
import {UtilizationBreakerModule} from "../src/modules/UtilizationBreakerModule.sol";
import {PositionGuardModule} from "../src/modules/PositionGuardModule.sol";
import {PremiumValidatorModule} from "../src/modules/PremiumValidatorModule.sol";
import {IntentValidatorModule} from "../src/modules/IntentValidatorModule.sol";
import {SpokePermissions} from "../src/interfaces/Types.sol";

/// @title ConfigureModules
/// @notice Configures AaveShield modules for a specific spoke.
///         Run after DeployAaveShield and after the spoke admin has claimed admin rights.
contract ConfigureModules is Script {
    function run() external {
        address routerAddr = vm.envAddress("ROUTER");
        address spokeAddr = vm.envAddress("SPOKE");
        address hubAddr = vm.envAddress("HUB");
        address oracleAddr = vm.envAddress("ORACLE");

        AaveShieldRouter router = AaveShieldRouter(routerAddr);

        vm.startBroadcast();

        // Claim spoke admin and grant full permissions (deployer is both owner and admin)
        router.claimSpokeAdmin(spokeAddr);
        router.setSpokeAdminPermissions(spokeAddr, SpokePermissions({
            canEnableModules: true,
            canConfigureThresholds: true,
            canToggleHardMode: true,
            canSetCustomFees: true
        }));

        // Enable all 8 modules for this spoke
        bytes32[8] memory moduleIds = [
            keccak256("AAVESHIELD_HUB_INVARIANT"),
            keccak256("AAVESHIELD_ORACLE_VALIDATOR"),
            keccak256("AAVESHIELD_LIQUIDATION_GUARD"),
            keccak256("AAVESHIELD_FLASH_LOAN_SHIELD"),
            keccak256("AAVESHIELD_UTILIZATION_BREAKER"),
            keccak256("AAVESHIELD_POSITION_GUARD"),
            keccak256("AAVESHIELD_PREMIUM_VALIDATOR"),
            keccak256("AAVESHIELD_INTENT_VALIDATOR")
        ];

        for (uint256 i; i < 8; i++) {
            router.enableModule(spokeAddr, moduleIds[i]);
        }
        console.log("All 8 modules enabled for spoke:", spokeAddr);

        // Configure HubInvariantModule
        router.configureModule(spokeAddr, moduleIds[0], abi.encode(
            HubInvariantModule.HubInvariantConfig({
                hub: hubAddr,
                liquidityEpsilonBps: 10,
                shareEpsilonBps: 50,
                maxDeficitRatio: 1000,
                maxPremiumOffset: 1e27,
                punitiveFee: 500,
                initialized: true
            })
        ));

        // Configure OracleValidatorModule
        router.configureModule(spokeAddr, moduleIds[1], abi.encode(
            OracleValidatorModule.OracleConfig({
                oracle: oracleAddr,
                maxStalenessSeconds: 3600,
                emaDeviationThresholdBps: 500,
                emaAlphaWad: 0.1e18,
                emaHalfLifeSeconds: 3600,
                intraBlockDeviationBps: 1000,
                punitiveFee: 200,
                initialized: true
            })
        ));

        // Configure LiquidationGuardModule
        router.configureModule(spokeAddr, moduleIds[2], abi.encode(
            LiquidationGuardModule.LiquidationConfig({
                maxCollateralToDebtRatioBps: 12000,
                minLiquidationAmountUsd: 100e18,
                maxLiquidationsPerBlock: 3,
                minPostLiquidationHF: 1e18,
                punitiveFee: 300,
                initialized: true
            })
        ));

        // Configure FlashLoanShieldModule
        router.configureModule(spokeAddr, moduleIds[3], abi.encode(
            FlashLoanShieldModule.FlashLoanConfig({
                maxSameBlockSupplyWithdraw: 1_000_000e18,
                maxOperationsPerBlock: 5,
                maxReservesPerBlock: 3,
                detectSupplyAndBorrow: true,
                detectSupplyAndWithdraw: true,
                detectCrossAddressLiquidation: true,
                punitiveFee: 100,
                initialized: true
            })
        ));

        // Configure UtilizationBreakerModule
        router.configureModule(spokeAddr, moduleIds[4], abi.encode(
            UtilizationBreakerModule.UtilizationConfig({
                softBreakerBps: 8500,
                hardBreakerBps: 9500,
                maxVelocityBpsPerHour: 2000,
                sweepRateLimitPerWindow: 10_000_000e18,
                sweepWindowSeconds: 3600,
                softBreakerFee: 50,
                punitiveFee: 500,
                hub: hubAddr,
                initialized: true
            })
        ));

        // Configure PositionGuardModule
        router.configureModule(spokeAddr, moduleIds[5], abi.encode(
            PositionGuardModule.PositionGuardConfig({
                maxPositionChangeBps: 5000,
                rateLimitWindowSeconds: 3600,
                whaleThresholdUsd: 10_000_000e18,
                whaleMaxChangeBps: 500,
                punitiveFee: 200,
                initialized: true
            })
        ));

        // Configure PremiumValidatorModule
        router.configureModule(spokeAddr, moduleIds[6], abi.encode(
            PremiumValidatorModule.PremiumConfig({
                hub: hubAddr,
                maxOffsetDelta: 1e25,
                maxSharesDelta: 1e25,
                maxDeficitReportsPerWindow: 5,
                deficitWindowSeconds: 3600,
                maxDeficitAmountPerReport: 1_000_000e18,
                punitiveFee: 300,
                blockHaltedSpokePremium: true,
                initialized: true
            })
        ));

        // Configure IntentValidatorModule
        router.configureModule(spokeAddr, moduleIds[7], abi.encode(
            IntentValidatorModule.IntentConfig({
                detectCrossChainReplay: true,
                validateApprovals: true,
                maxDeadlineFromNow: 86400,
                maxDelegatedOpsPerBlock: 10,
                punitiveFee: 200,
                initialized: true
            })
        ));

        console.log("All modules configured for spoke:", spokeAddr);

        vm.stopBroadcast();
    }
}
