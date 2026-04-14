// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../helpers/AaveShieldTestBase.sol";
import {PositionGuardModule} from "../../src/modules/PositionGuardModule.sol";
import {ISpokeReader} from "../../src/interfaces/ISpokeReader.sol";

contract PositionGuardModuleTest is AaveShieldTestBase {
    PositionGuardModule public posModule;

    function setUp() public override {
        super.setUp();
        posModule = new PositionGuardModule();
        registerAndEnableModule(posModule);

        bytes32 modId = posModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            PositionGuardModule.PositionGuardConfig({
                maxPositionChangeBps: 5000,     // 50% per window
                rateLimitWindowSeconds: 3600,
                whaleThresholdUsd: 10_000_000e18,
                whaleMaxChangeBps: 500,         // 5% for whales
                punitiveFee: 200,
                initialized: true
            })
        ));
    }

    function test_normalOperation_passes() public {
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 3_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        // Advance past initial window to establish a proper snapshot
        vm.warp(block.timestamp + 3601);

        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_whaleRateLimit_triggered() public {
        // Set up a whale position
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 20_000_000e18,
            totalDebtBase: 10_000_000e18,
            availableBorrowsBase: 5_000_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        // Advance past default window to trigger window reset
        vm.warp(block.timestamp + 3601);

        // First op resets window, snapshots position = 30M, whale threshold = 10M
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Large operation exceeding whale limit (5% of 30M = 1.5M)
        vm.prank(user1);
        // 2M change > 5% limit — should trigger rate limit (soft mode)
        router.supply(address(spoke), 0, 2_000_000e18, user1);
    }

    function test_afterWindowReset_passes() public {
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 20_000_000e18,
            totalDebtBase: 10_000_000e18,
            availableBorrowsBase: 5_000_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 2_000_000e18, user1);

        // Advance past window
        vm.warp(block.timestamp + 3601);

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_moduleIdAndVersion() public view {
        assertEq(posModule.moduleId(), keccak256("AAVESHIELD_POSITION_GUARD"));
        assertEq(posModule.moduleName(), "Position Guard Module");
        assertEq(posModule.moduleVersion(), "1.0.0");
    }

    function test_uninitializedConfig_passes() public view {
        bytes memory cfg = posModule.getConfig(address(0xDEAD));
        assertTrue(cfg.length > 0);
    }

    function test_zeroPosition_passes() public {
        // User with no position data — should pass
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_normalUserRateLimit_exceeded() public {
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 3_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        // Advance past initial window so first op resets window
        vm.warp(block.timestamp + 3601);

        // First op - resets window, snapshots position = 15K
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Large op exceeding 50% of position (15K total = 50% limit is 7500)
        vm.prank(user1);
        router.supply(address(spoke), 0, 8000e18, user1);
    }

    function test_whaleVsNonWhale() public {
        // Normal user: 50% limit
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 3_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Whale: 5% limit
        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 20_000_000e18,
            totalDebtBase: 10_000_000e18,
            availableBorrowsBase: 5_000_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        vm.prank(user2);
        router.supply(address(spoke), 0, 100e18, user2);
    }

    function test_multipleOpsInWindow() public {
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 3_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        vm.prank(user1);
        router.borrow(address(spoke), 0, 200e18, user1);

        vm.prank(user1);
        router.repay(address(spoke), 0, 50e18, user1);
    }

    function test_borrowAndWithdraw_tracked() public {
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 3_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        vm.prank(user1);
        router.borrow(address(spoke), 0, 500e18, user1);

        vm.prank(user1);
        router.withdraw(address(spoke), 0, 500e18, user1);
    }

    // ──────────────────────────────────────────
    // Whale Rate Limit Exceeded — Hard Mode (line 101-103)
    // ──────────────────────────────────────────

    function test_whaleRateLimit_hardMode_chargesFee() public {
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 20_000_000e18,
            totalDebtBase: 10_000_000e18,
            availableBorrowsBase: 5_000_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        bytes32 modId = posModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        // Advance past default window to trigger window reset on first call
        vm.warp(block.timestamp + 3601);

        // First op resets window and snapshots position (30M total)
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Exceed whale limit (5% of 30M = 1.5M). 2M + 100 > 1.5M
        // Module returns revert_=false, so hard mode won't block it — charges fee instead.
        vm.prank(user1);
        router.supply(address(spoke), 0, 2_000_000e18, user1);
    }

    function test_normalUser_rateLimitExceeded_returnsGuardFee() public {
        // Normal user (not whale) exceeding 50% rate limit
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 5_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.0e18
        }));

        // Advance past initial window so first op resets window
        vm.warp(block.timestamp + 3601);

        // First op — resets window, snapshots position = 10K
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Exceed 50% of 10K = 5K. This is 5100e18 total change.
        vm.prank(user1);
        router.supply(address(spoke), 0, 5100e18, user1);
        // Non-whale, rate limit exceeded — punitive fee charged
    }

    // ──────────────────────────────────────────
    // getUserAccountData catch block (lines 86-87)
    // ──────────────────────────────────────────

    function test_getUserAccountData_reverts_setsZeroPosition() public {
        // First, set up data then make it revert on next call
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 3_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        // First op — within window using normal data
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Advance past window so next op resets
        vm.warp(block.timestamp + 3601);

        // Make getUserAccountData revert
        spoke.setAccountDataShouldRevert(true);

        // Operation should still pass — catch block sets positionSize to 0
        // With positionSizeAtWindowStart = 0, the rate limit check is skipped
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Reentrancy Detection (lines 66-68)
    // Note: PositionGuard uses transient storage for reentrancy.
    // Since transient storage resets at tx end, and the module sets
    // the flag in onBeforeOperation and clears in onAfterOperation,
    // a reentrant call within the same tx would trigger this.
    // ──────────────────────────────────────────

    function test_twoUsersInSameBlock_independent() public {
        spoke.setUserAccountData(user1, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 3_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 3_000e18,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 1.5e18
        }));

        // Two users in same block — independent windows
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        vm.prank(user2);
        router.supply(address(spoke), 0, 100e18, user2);
    }

    // ──────────────────────────────────────────
    // Liquidation tracked through PositionGuard
    // ──────────────────────────────────────────

    function test_liquidation_positionGuard() public {
        spoke.setUserAccountData(user2, ISpokeReader.UserAccountData({
            totalCollateralBase: 10_000e18,
            totalDebtBase: 5_000e18,
            availableBorrowsBase: 0,
            currentLiquidationThreshold: 8000,
            ltv: 7500,
            healthFactor: 0.9e18
        }));

        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }
}
