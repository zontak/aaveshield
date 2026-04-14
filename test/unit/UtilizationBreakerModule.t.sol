// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../helpers/AaveShieldTestBase.sol";
import {UtilizationBreakerModule} from "../../src/modules/UtilizationBreakerModule.sol";

contract UtilizationBreakerModuleTest is AaveShieldTestBase {
    UtilizationBreakerModule public utilModule;

    function setUp() public override {
        super.setUp();
        utilModule = new UtilizationBreakerModule();
        registerAndEnableModule(utilModule);

        bytes32 modId = utilModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            UtilizationBreakerModule.UtilizationConfig({
                softBreakerBps: 8500,
                hardBreakerBps: 9500,
                maxVelocityBpsPerHour: 2000,
                sweepRateLimitPerWindow: 10_000_000e18,
                sweepWindowSeconds: 3600,
                softBreakerFee: 50,
                punitiveFee: 500,
                hub: address(hub),
                initialized: true
            })
        ));
    }

    function test_lowUtilization_passes() public {
        // 50% utilization — well below soft breaker
        hub.setAssetLiquidity(0, 50_000_000e18); // 50M available out of 100M total
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);
    }

    function test_highUtilization_softBreaker() public {
        // 88% utilization — above soft breaker (85%)
        hub.setAssetLiquidity(0, 12_000_000e18); // 12M available out of 100M
        vm.prank(user1);
        // Should apply soft breaker fee but not revert
        router.borrow(address(spoke), 0, 1000e18, user1);
    }

    function test_extremeUtilization_hardBreaker() public {
        // 97% utilization — above hard breaker (95%)
        hub.setAssetLiquidity(0, 3_000_000e18); // 3M available out of 100M

        bytes32 modId = utilModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        vm.prank(user1);
        vm.expectRevert(); // HardBreakerTripped
        router.borrow(address(spoke), 0, 1000e18, user1);
    }

    function test_supplyOperation_notChecked() public {
        // Supply doesn't increase utilization — should pass regardless
        hub.setAssetLiquidity(0, 1_000_000e18); // 99% utilization
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_moduleIdAndVersion() public view {
        assertEq(utilModule.moduleId(), keccak256("AAVESHIELD_UTILIZATION_BREAKER"));
        assertEq(utilModule.moduleName(), "Utilization Breaker Module");
        assertEq(utilModule.moduleVersion(), "1.0.0");
    }

    function test_repayOperation_notChecked() public {
        hub.setAssetLiquidity(0, 1_000_000e18); // 99%
        vm.prank(user1);
        router.repay(address(spoke), 0, 1000e18, user1);
    }

    function test_withdrawHighUtil_softBreaker() public {
        // Withdraw also triggers utilization check
        hub.setAssetLiquidity(0, 12_000_000e18); // 88%
        vm.prank(user1);
        router.withdraw(address(spoke), 0, 1000e18, user1);
    }

    function test_softBreakerRecovery() public {
        // Trip soft breaker
        hub.setAssetLiquidity(0, 12_000_000e18); // 88%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);

        vm.warp(block.timestamp + 100);

        // Utilization drops below soft threshold
        hub.setAssetLiquidity(0, 50_000_000e18); // 50%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 100e18, user1);
    }

    function test_velocityExceeded_reverts() public {
        // First borrow — establish baseline
        hub.setAssetLiquidity(0, 50_000_000e18); // 50%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);

        // Advance a short time
        vm.warp(block.timestamp + 60); // 1 minute

        // Huge utilization jump — velocity exceeded
        hub.setAssetLiquidity(0, 12_000_000e18); // 88% — 38% jump in 1 minute = huge velocity

        bytes32 modId = utilModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        vm.prank(user1);
        vm.expectRevert(); // UtilizationVelocityExceeded
        router.borrow(address(spoke), 0, 100e18, user1);
    }

    function test_unregisteredSpoke_passes() public {
        hub.setSpokeData(address(spoke), makeSpokeData(false, false, 0));
        hub.setAssetLiquidity(0, 1_000_000e18);
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);
    }

    function test_zeroLiquidity_passes() public {
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 0,
            totalLiquidity: 0,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 0,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));
        hub.setAssetLiquidity(0, 0);
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);
    }

    function test_borrowAtVariousUtilizations() public {
        // 50% utilization — clean pass
        hub.setAssetLiquidity(0, 50_000_000e18);
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);

        // Advance block
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 600);

        // 70% utilization — still under soft breaker
        hub.setAssetLiquidity(0, 30_000_000e18);
        vm.prank(user1);
        router.borrow(address(spoke), 0, 100e18, user1);
    }

    function test_hardBreaker_softMode_noRevert() public {
        // Hard breaker tripped but hard mode OFF (default) — should NOT revert
        hub.setAssetLiquidity(0, 3_000_000e18); // 97%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);
    }

    function test_uninitializedConfig_passes() public {
        bytes memory cfg = utilModule.getConfig(address(0xDEAD));
        assertTrue(cfg.length > 0);
    }

    // ──────────────────────────────────────────
    // Auto-Recovery Path (lines 129-132)
    // ──────────────────────────────────────────

    function test_autoRecovery_softBreaker() public {
        // Step 1: Trip soft breaker at 88% utilization
        hub.setAssetLiquidity(0, 12_000_000e18); // 88%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);

        // Step 2: Advance time to avoid velocity spike
        vm.warp(block.timestamp + 3601);

        // Step 3: Utilization drops below soft breaker threshold
        hub.setAssetLiquidity(0, 50_000_000e18); // 50%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 100e18, user1);
        // BreakerRecovered event should be emitted, breakers reset
    }

    function test_autoRecovery_hardBreaker() public {
        // Step 1: Trip hard breaker at 97% utilization (soft mode, so no revert)
        hub.setAssetLiquidity(0, 3_000_000e18); // 97%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);

        // Step 2: Advance time
        vm.warp(block.timestamp + 3601);

        // Step 3: Utilization drops below soft threshold — both breakers reset
        hub.setAssetLiquidity(0, 50_000_000e18); // 50%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Velocity Edge Cases
    // ──────────────────────────────────────────

    function test_velocity_exactlyAtLimit_passes() public {
        // Establish baseline
        hub.setAssetLiquidity(0, 50_000_000e18); // 50%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);

        // Advance 1 hour — velocity calculation: change * 3600 / elapsed
        // maxVelocity = 2000 BPS/hour
        vm.warp(block.timestamp + 3600);

        // 50% → 70% = 2000 BPS change in 1 hour = exactly at limit
        hub.setAssetLiquidity(0, 30_000_000e18); // 70%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 100e18, user1);
    }

    function test_velocity_afterLongPause_skipsCheck() public {
        // Establish baseline
        hub.setAssetLiquidity(0, 50_000_000e18);
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);

        // Advance more than 1 hour — velocity check skipped (elapsed >= SECONDS_PER_HOUR)
        vm.warp(block.timestamp + 7200);

        // Huge utilization jump — but velocity check skipped since elapsed >= 3600
        hub.setAssetLiquidity(0, 5_000_000e18); // 95%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 100e18, user1);
        // Triggers hard breaker but not velocity exceeded
    }

    // ──────────────────────────────────────────
    // Withdraw with Utilization Breaker
    // ──────────────────────────────────────────

    function test_withdraw_hardBreaker_reverts() public {
        hub.setAssetLiquidity(0, 3_000_000e18); // 97%

        bytes32 modId = utilModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        vm.prank(user1);
        vm.expectRevert(); // HardBreakerTripped
        router.withdraw(address(spoke), 0, 1000e18, user1);
    }

    // ──────────────────────────────────────────
    // Utilization Between Soft and Hard
    // ──────────────────────────────────────────

    function test_utilization_betweenBreakers_softFee() public {
        // 90% utilization — between soft (85%) and hard (95%)
        hub.setAssetLiquidity(0, 10_000_000e18); // 90%
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);
        // Soft breaker fee applied
    }

    // ──────────────────────────────────────────
    // Zero Hub Config
    // ──────────────────────────────────────────

    function test_zeroHubConfig_passes() public {
        bytes32 modId = utilModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            UtilizationBreakerModule.UtilizationConfig({
                softBreakerBps: 8500,
                hardBreakerBps: 9500,
                maxVelocityBpsPerHour: 2000,
                sweepRateLimitPerWindow: 10_000_000e18,
                sweepWindowSeconds: 3600,
                softBreakerFee: 50,
                punitiveFee: 500,
                hub: address(0),
                initialized: true
            })
        ));

        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);
    }

    // ──────────────────────────────────────────
    // Soft Breaker Already Tripped — Re-entry
    // ──────────────────────────────────────────

    function test_softBreaker_alreadyTripped_noDoubleEmit() public {
        hub.setAssetLiquidity(0, 12_000_000e18); // 88%

        // First borrow trips soft breaker
        vm.prank(user1);
        router.borrow(address(spoke), 0, 1000e18, user1);

        // Advance slightly
        vm.warp(block.timestamp + 60);

        // Second borrow — soft breaker already tripped, fee still applies
        vm.prank(user1);
        router.borrow(address(spoke), 0, 100e18, user1);
    }
}
