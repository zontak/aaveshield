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

/// @title DeployAaveShield
/// @notice Deploys the AaveShield Router and all 8 security modules
contract DeployAaveShield is Script {
    function run() external {
        address deployer = msg.sender;
        address treasury = vm.envOr("TREASURY", deployer);

        vm.startBroadcast();

        // 1. Deploy Router
        AaveShieldRouter router = new AaveShieldRouter(deployer, treasury);
        console.log("AaveShieldRouter:", address(router));

        // 2. Deploy all 8 modules
        HubInvariantModule hubInvariant = new HubInvariantModule();
        OracleValidatorModule oracleValidator = new OracleValidatorModule();
        LiquidationGuardModule liquidationGuard = new LiquidationGuardModule();
        FlashLoanShieldModule flashLoanShield = new FlashLoanShieldModule();
        UtilizationBreakerModule utilizationBreaker = new UtilizationBreakerModule();
        PositionGuardModule positionGuard = new PositionGuardModule();
        PremiumValidatorModule premiumValidator = new PremiumValidatorModule();
        IntentValidatorModule intentValidator = new IntentValidatorModule();

        console.log("HubInvariantModule:", address(hubInvariant));
        console.log("OracleValidatorModule:", address(oracleValidator));
        console.log("LiquidationGuardModule:", address(liquidationGuard));
        console.log("FlashLoanShieldModule:", address(flashLoanShield));
        console.log("UtilizationBreakerModule:", address(utilizationBreaker));
        console.log("PositionGuardModule:", address(positionGuard));
        console.log("PremiumValidatorModule:", address(premiumValidator));
        console.log("IntentValidatorModule:", address(intentValidator));

        // 3. Register all modules with the router
        router.registerModule(address(hubInvariant));
        router.registerModule(address(oracleValidator));
        router.registerModule(address(liquidationGuard));
        router.registerModule(address(flashLoanShield));
        router.registerModule(address(utilizationBreaker));
        router.registerModule(address(positionGuard));
        router.registerModule(address(premiumValidator));
        router.registerModule(address(intentValidator));

        console.log("All 8 modules registered");

        vm.stopBroadcast();
    }
}
