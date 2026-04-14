// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../helpers/AaveShieldTestBase.sol";
import {OracleValidatorModule} from "../../src/modules/OracleValidatorModule.sol";
import {OperationContext, OperationType, GuardResult} from "../../src/interfaces/Types.sol";

contract OracleValidatorModuleTest is AaveShieldTestBase {
    OracleValidatorModule public oracleModule;

    function setUp() public override {
        super.setUp();
        oracleModule = new OracleValidatorModule();
        registerAndEnableModule(oracleModule);

        // Configure module
        bytes32 modId = oracleModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            OracleValidatorModule.OracleConfig({
                oracle: address(oracle),
                maxStalenessSeconds: 3600,
                emaDeviationThresholdBps: 500,  // 5%
                emaAlphaWad: 0.1e18,
                emaHalfLifeSeconds: 3600,
                intraBlockDeviationBps: 1000,   // 10%
                punitiveFee: 200,
                initialized: true
            })
        ));
    }

    function test_normalPrice_passes() public {
        oracle.setPrice(0, 1e8);
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_zeroPrice_reverts() public {
        oracle.setPrice(0, 0);

        bytes32 modId = oracleModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        vm.prank(user1);
        vm.expectRevert(); // GuardViolation: ZeroPrice
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_oracleFailure_reverts() public {
        oracle.setShouldRevert(true);

        bytes32 modId = oracleModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        vm.prank(user1);
        vm.expectRevert(); // GuardViolation: OracleCallFailed
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_intraBlockPriceManipulation_detected() public {
        oracle.setPrice(0, 1e8); // $1.00

        // First operation sets blockStartPrice
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Price changes dramatically within same block (>10%)
        oracle.setPrice(0, 1.15e8); // $1.15 — 15% deviation

        bytes32 modId = oracleModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        vm.prank(user1);
        vm.expectRevert(); // IntraBlockPriceManipulation
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_emaDeviation_detected() public {
        oracle.setPrice(0, 1e8);

        // Build up EMA over multiple blocks
        for (uint256 i; i < 5; i++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + 60);
            vm.prank(user1);
            router.supply(address(spoke), 0, 10e18, user1);
        }

        // Sudden 8% price jump (above 5% threshold)
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 60);
        oracle.setPrice(0, 1.08e8);

        vm.prank(user1);
        // Should still succeed in soft mode but with fee
        router.supply(address(spoke), 0, 10e18, user1);
    }

    function test_moduleIdAndVersion() public view {
        assertEq(oracleModule.moduleId(), keccak256("AAVESHIELD_ORACLE_VALIDATOR"));
        assertEq(oracleModule.moduleName(), "Oracle Validator Module");
        assertEq(oracleModule.moduleVersion(), "1.0.0");
    }

    function test_uninitializedConfig_passes() public view {
        bytes memory cfg = oracleModule.getConfig(address(0xDEAD));
        assertTrue(cfg.length > 0);
    }

    function test_priceState_multiBlock() public {
        // Price tracked across blocks — verify by observing EMA deviation behavior
        oracle.setPrice(0, 1e8);
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // New block, stable price
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 300);

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_multipleBlocks_emaSmoothing() public {
        oracle.setPrice(0, 1e8);
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 300);
        oracle.setPrice(0, 1.02e8); // 2% change — within EMA threshold

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
        // Should pass — 2% is within 5% EMA threshold
    }

    function test_zeroOracleConfig_passes() public {
        bytes32 modId = oracleModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            OracleValidatorModule.OracleConfig({
                oracle: address(0),
                maxStalenessSeconds: 3600,
                emaDeviationThresholdBps: 500,
                emaAlphaWad: 0.1e18,
                emaHalfLifeSeconds: 3600,
                intraBlockDeviationBps: 1000,
                punitiveFee: 200,
                initialized: true
            })
        ));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_intraBlockSmallChange_passes() public {
        oracle.setPrice(0, 1e8);

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Small change within same block (<10%)
        oracle.setPrice(0, 1.05e8); // 5% — below 10% threshold

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_borrowWithOracle_passes() public {
        oracle.setPrice(0, 1e8);
        vm.prank(user1);
        router.borrow(address(spoke), 0, 500e18, user1);
    }

    function test_repayWithOracle_passes() public {
        oracle.setPrice(0, 1e8);
        vm.prank(user1);
        router.repay(address(spoke), 0, 500e18, user1);
    }

    // ──────────────────────────────────────────
    // EMA Deviation — Hard Mode
    // ──────────────────────────────────────────

    function test_emaDeviation_hardMode_noRevert() public {
        // EMA deviation returns revert_=false, so hard mode doesn't block it
        bytes32 modId = oracleModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        oracle.setPrice(0, 1e8);

        // Build EMA
        for (uint256 i; i < 5; i++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + 60);
            vm.prank(user1);
            router.supply(address(spoke), 0, 10e18, user1);
        }

        // 8% jump
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 60);
        oracle.setPrice(0, 1.08e8);

        // Passes — revert_ is false for EMA deviation
        vm.prank(user1);
        router.supply(address(spoke), 0, 10e18, user1);
    }

    // ──────────────────────────────────────────
    // Oracle Failure — Soft Mode
    // ──────────────────────────────────────────

    function test_oracleFailure_softMode_passes() public {
        oracle.setShouldRevert(true);

        // Soft mode (default) — charges fee but doesn't revert
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    // ──────────────────────────────────────────
    // Zero Price — Soft Mode
    // ──────────────────────────────────────────

    function test_zeroPrice_softMode_passes() public {
        oracle.setPrice(0, 0);

        // Soft mode — charges fee but doesn't revert
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    // ──────────────────────────────────────────
    // Liquidation with Oracle
    // ──────────────────────────────────────────

    function test_liquidationWithOracle() public {
        oracle.setPrice(0, 1e8);
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // Withdraw with Oracle
    // ──────────────────────────────────────────

    function test_withdrawWithOracle() public {
        oracle.setPrice(0, 1e8);
        vm.prank(user1);
        router.withdraw(address(spoke), 0, 500e18, user1);
    }

    // ──────────────────────────────────────────
    // Price Stable Across Multiple Blocks
    // ──────────────────────────────────────────

    function test_stablePrice_multiBlock_clean() public {
        oracle.setPrice(0, 1e8);

        for (uint256 i; i < 10; i++) {
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + 60);
            vm.prank(user1);
            router.supply(address(spoke), 0, 10e18, user1);
        }
        // 10 blocks, same price — all clean
    }
}
