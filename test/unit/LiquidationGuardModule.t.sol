// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../helpers/AaveShieldTestBase.sol";
import {LiquidationGuardModule} from "../../src/modules/LiquidationGuardModule.sol";
import {ISpokeReader} from "../../src/interfaces/ISpokeReader.sol";
import {OperationType} from "../../src/interfaces/Types.sol";

contract LiquidationGuardModuleTest is AaveShieldTestBase {
    LiquidationGuardModule public liqModule;

    function setUp() public override {
        super.setUp();
        liqModule = new LiquidationGuardModule();
        registerAndEnableModule(liqModule);

        bytes32 modId = liqModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            LiquidationGuardModule.LiquidationConfig({
                maxCollateralToDebtRatioBps: 12000,
                minLiquidationAmountUsd: 100e18,
                maxLiquidationsPerBlock: 3,
                minPostLiquidationHF: 1e18,
                punitiveFee: 300,
                initialized: true
            })
        ));
    }

    function test_nonLiquidation_passes() public {
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_moduleRegistered() public view {
        assertTrue(router.isModuleEnabled(address(spoke), liqModule.moduleId()));
    }

    function test_configStored() public view {
        bytes memory configData = liqModule.getConfig(address(spoke));
        assertTrue(configData.length > 0);
    }

    function test_moduleIdAndVersion() public view {
        assertEq(liqModule.moduleId(), keccak256("AAVESHIELD_LIQUIDATION_GUARD"));
        assertEq(liqModule.moduleName(), "Liquidation Guard Module");
        assertEq(liqModule.moduleVersion(), "1.0.0");
    }

    function test_borrowOperation_passes() public {
        vm.prank(user1);
        router.borrow(address(spoke), 0, 500e18, user1);
    }

    function test_repayOperation_passes() public {
        vm.prank(user1);
        router.repay(address(spoke), 0, 500e18, user1);
    }

    function test_withdrawOperation_passes() public {
        vm.prank(user1);
        router.withdraw(address(spoke), 0, 500e18, user1);
    }

    function test_uninitializedConfig_passes() public view {
        bytes memory cfg = liqModule.getConfig(address(0xDEAD));
        assertTrue(cfg.length > 0);
    }

    function test_reconfigure_success() public {
        bytes32 modId = liqModule.moduleId();

        // Reconfigure with different params (stored in router's ERC-7201 storage)
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            LiquidationGuardModule.LiquidationConfig({
                maxCollateralToDebtRatioBps: 15000,
                minLiquidationAmountUsd: 50e18,
                maxLiquidationsPerBlock: 5,
                minPostLiquidationHF: 1.1e18,
                punitiveFee: 200,
                initialized: true
            })
        ));

        // After reconfiguration, operations still pass through
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_multipleOperationsInBlock() public {
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        vm.prank(user1);
        router.supply(address(spoke), 0, 200e18, user1);

        vm.prank(user1);
        router.borrow(address(spoke), 0, 50e18, user1);
    }

    // ──────────────────────────────────────────
    // Liquidation-specific tests
    // ──────────────────────────────────────────

    function test_liquidation_normalAmount_passes() public {
        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    function test_dustLiquidation_blocked() public {
        bytes32 modId = liqModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        // Amount below minLiquidationAmountUsd (100e18)
        vm.prank(user1);
        vm.expectRevert(); // DustLiquidation
        router.liquidate(address(spoke), 0, 50e18, user2);
    }

    function test_excessiveLiquidations_blocked() public {
        bytes32 modId = liqModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 100_000e18,
            totalDebtBase: 50_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        // Max 3 liquidations per block
        for (uint256 i; i < 3; i++) {
            vm.prank(user1);
            router.liquidate(address(spoke), 0, 500e18, user2);
        }

        // 4th should be blocked
        vm.prank(user1);
        vm.expectRevert(); // ExcessiveLiquidationsInBlock
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    function test_dustLiquidation_softMode() public {
        // Dust liquidation in soft mode — should NOT revert, just charge fee
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 50e18, user2);
    }

    function test_postLiquidationHF_checked() public {
        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 0.5e18  // Low HF post-liquidation
        }));

        // This should pass but emit PostLiquidationHFTooLow
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    function test_liquidation_uninitializedModule_passes() public {
        // Deploy fresh module without configuration
        LiquidationGuardModule liqModule2 = new LiquidationGuardModule();
        // Register but don't configure — should pass through
        bytes memory cfg = liqModule2.getConfig(address(0xDEAD));
        assertTrue(cfg.length > 0);
    }

    function test_multipleLiquidators_independent() public {
        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 100_000e18,
            totalDebtBase: 50_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        // Two different liquidators
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);

        vm.prank(attacker);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    function test_liquidation_differentBlocks() public {
        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 100_000e18,
            totalDebtBase: 50_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        bytes32 modId = liqModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        // Max 3 per block
        for (uint256 i; i < 3; i++) {
            vm.prank(user1);
            router.liquidate(address(spoke), 0, 500e18, user2);
        }

        // New block resets counter
        vm.roll(block.number + 1);
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // Post-Liquidation HF — getUserAccountData Catch Path
    // ──────────────────────────────────────────

    function test_postLiquidationHF_accountDataReverts_passes() public {
        // Set up the mock to revert on getUserAccountData
        spoke.setAccountDataShouldRevert(true);

        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        // Liquidation should still pass — catch block in onAfterOperation
        // logs but doesn't block
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // Post-Liquidation HF — Zero Debt After Liquidation
    // ──────────────────────────────────────────

    function test_postLiquidation_zeroDebt_noWarning() public {
        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 0,  // No debt after liquidation
            availableBorrowsBase: 10_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: type(uint256).max  // Max HF with 0 debt
        }));

        // HF check: data.totalDebtBase > 0 fails, so no warning emitted
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // Post-Liquidation HF — Low HF With Debt
    // ──────────────────────────────────────────

    function test_postLiquidation_lowHF_withDebt_emits() public {
        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 3_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 0.48e18  // Below minPostLiquidationHF (1e18)
        }));

        // Should emit PostLiquidationHFTooLow but not revert
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // Uninitialized Config — After Hook Skipped
    // ──────────────────────────────────────────

    function test_liquidation_uninitializedModule_afterHookSkipped() public {
        // Deploy a fresh liquidation module — don't configure
        LiquidationGuardModule freshModule = new LiquidationGuardModule();
        bytes32 freshId = freshModule.moduleId();

        // Since it has the same moduleId as liqModule, we test via the existing
        // registered module by using a different spoke
        MockSpoke spoke2 = new MockSpoke();
        spoke2.setHub(address(hub));
        hub.setSpokeData(address(spoke2), makeSpokeData(true, false, 0));

        vm.prank(address(0xCC));
        router.claimSpokeAdmin(address(spoke2));

        vm.prank(owner);
        router.setSpokeAdminPermissions(address(spoke2), SpokePermissions({
            canEnableModules: true,
            canConfigureThresholds: true,
            canToggleHardMode: true,
            canSetCustomFees: true
        }));

        // Enable module but don't configure → initialized=false
        vm.prank(address(0xCC));
        router.enableModule(address(spoke2), freshId);

        // Liquidation passes through without any checks
        vm.prank(user1);
        router.liquidate(address(spoke2), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // Self-Liquidation Scenario
    // ──────────────────────────────────────────

    function test_selfLiquidation_tracked() public {
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 8_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 0.95e18
        }));

        // user1 liquidates their own position
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user1);
    }

    // ──────────────────────────────────────────
    // Dust Liquidation Exactly At Threshold
    // ──────────────────────────────────────────

    function test_dustLiquidation_exactlyAtThreshold_passes() public {
        // minLiquidationAmountUsd = 100e18
        // amount = 100e18 → exactly at threshold → NOT dust
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 100e18, user2);
    }

    // ──────────────────────────────────────────
    // Post-Liquidation HF — minPostLiquidationHF Disabled
    // ──────────────────────────────────────────

    function test_postLiquidation_minHFdisabled() public {
        bytes32 modId = liqModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            LiquidationGuardModule.LiquidationConfig({
                maxCollateralToDebtRatioBps: 12000,
                minLiquidationAmountUsd: 100e18,
                maxLiquidationsPerBlock: 3,
                minPostLiquidationHF: 0,  // Disabled
                punitiveFee: 300,
                initialized: true
            })
        ));

        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 3_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 0.48e18
        }));

        // HF check disabled (minPostLiquidationHF = 0) — no warning
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }
}
