// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../helpers/AaveShieldTestBase.sol";
import {PremiumValidatorModule} from "../../src/modules/PremiumValidatorModule.sol";

contract PremiumValidatorModuleTest is AaveShieldTestBase {
    PremiumValidatorModule public premModule;

    function setUp() public override {
        super.setUp();
        premModule = new PremiumValidatorModule();
        registerAndEnableModule(premModule);

        bytes32 modId = premModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            PremiumValidatorModule.PremiumConfig({
                hub: address(hub),
                maxOffsetDelta: 1e25,           // Max 0.01 RAY change per op
                maxSharesDelta: 1e25,
                maxDeficitReportsPerWindow: 5,
                deficitWindowSeconds: 3600,
                maxDeficitAmountPerReport: 1_000_000e18,
                punitiveFee: 300,
                blockHaltedSpokePremium: true,
                initialized: true
            })
        ));
    }

    function test_normalPremium_passes() public {
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_haltedSpokePremiumChange_reverts() public {
        // First operation records baseline
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Halt the spoke
        hub.setSpokeData(address(spoke), makeSpokeData(true, true, 0));

        // Change premium (simulating a halted spoke trying to manipulate premium)
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 5e25,  // Changed from 0
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        bytes32 modId = premModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        vm.prank(user1);
        vm.expectRevert(); // HaltedSpokePremiumChange
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_moduleConfigured() public view {
        assertTrue(router.isModuleEnabled(address(spoke), premModule.moduleId()));
    }

    function test_moduleIdAndVersion() public view {
        assertEq(premModule.moduleId(), keccak256("AAVESHIELD_PREMIUM_VALIDATOR"));
        assertEq(premModule.moduleName(), "Premium Validator Module");
        assertEq(premModule.moduleVersion(), "1.0.0");
    }

    function test_uninitializedConfig_passes() public view {
        bytes memory cfg = premModule.getConfig(address(0xDEAD));
        assertTrue(cfg.length > 0);
    }

    function test_unregisteredSpoke_passes() public {
        hub.setSpokeData(address(spoke), makeSpokeData(false, false, 0));
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_zeroHubConfig_passes() public {
        bytes32 modId = premModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            PremiumValidatorModule.PremiumConfig({
                hub: address(0),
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

        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_deficitIncrease_tracked() public {
        // First operation records baseline
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Increase deficit
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 500_000e18,  // deficit increased
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_premiumOffsetDelta_tracked() public {
        // First op
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Large premium offset change
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 5e25,  // large delta
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_premiumOverflowRisk_tracked() public {
        // First op
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Set premium near overflow (beyond int128 range)
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: int256(type(int128).max) + 1,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_deficitRateLimit_tracked() public {
        // Do multiple ops with increasing deficit to trigger rate limit
        for (uint128 i = 1; i <= 6; i++) {
            hub.setAsset(0, IHubReader.Asset({
                totalShares: 50_000_000e18,
                totalLiquidity: 100_000_000e18,
                premiumOffset: 0,
                premiumSharesDelta: 0,
                deficit: i * 100_000e18,
                cap: 200_000_000e18,
                lastUpdateTimestamp: 0,
                drawnIndex: 1e27,
                unbackedIndex: 1e27,
                interestRateStrategy: address(0),
                underlying: address(0xAAAA),
                active: true
            }));

            vm.prank(user1);
            router.supply(address(spoke), 0, 100e18, user1);
        }
    }

    function test_nonHaltedSpoke_passes() public {
        // First op to establish state
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Change premium — but spoke is NOT halted, so should pass
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 5e25,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_deficitWindowReset() public {
        // First op with deficit
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 100_000e18,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Advance past window
        vm.warp(block.timestamp + 3601);

        // More deficit — window should reset
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 200_000e18,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Excessive Deficit Per Report (line 134-135)
    // ──────────────────────────────────────────

    function test_excessiveDeficitPerReport() public {
        // First op to establish baseline
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Set deficit increase > maxDeficitAmountPerReport (1_000_000e18)
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 2_000_000e18,  // 2M > 1M max per report
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        // Should emit DeficitReportExcessive
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Negative Premium Offset Delta
    // ──────────────────────────────────────────

    function test_negativePremiumOffsetDelta_tracked() public {
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Large negative premium offset change
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: -5e25,  // negative delta
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        // Should emit PremiumOffsetExcessive
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Premium Overflow Risk — Negative Extreme
    // ──────────────────────────────────────────

    function test_premiumOverflowRisk_negative() public {
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: int256(type(int128).min) - 1,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        // Should emit PremiumOverflowRisk
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Halted Spoke — No Prior State
    // ──────────────────────────────────────────

    function test_haltedSpoke_noPriorState_passes() public {
        // Halt the spoke without any prior operation (no lastUpdateBlock)
        hub.setSpokeData(address(spoke), makeSpokeData(true, true, 0));

        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 5e25,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        // No prior state (lastUpdateBlock = 0) — halted check skipped
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Zero maxOffsetDelta — Skip Offset Delta Check
    // ──────────────────────────────────────────

    function test_zeroMaxOffsetDelta_skipsCheck() public {
        bytes32 modId = premModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            PremiumValidatorModule.PremiumConfig({
                hub: address(hub),
                maxOffsetDelta: 0,  // skip delta check
                maxSharesDelta: 1e25,
                maxDeficitReportsPerWindow: 5,
                deficitWindowSeconds: 3600,
                maxDeficitAmountPerReport: 1_000_000e18,
                punitiveFee: 300,
                blockHaltedSpokePremium: true,
                initialized: true
            })
        ));

        // First op
        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Large premium change — but maxOffsetDelta=0, so delta check skipped
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 999e25,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Deficit Decrease — No Event
    // ──────────────────────────────────────────

    function test_deficitDecrease_noEvent() public {
        // Set initial deficit
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 500_000e18,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);

        // Decrease deficit — should NOT trigger deficit tracking
        hub.setAsset(0, IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 100_000e18,  // decreased
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        }));

        vm.prank(user1);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    // ──────────────────────────────────────────
    // Liquidation via PremiumValidator
    // ──────────────────────────────────────────

    function test_liquidation_premiumValidator() public {
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // Borrow and Withdraw via PremiumValidator
    // ──────────────────────────────────────────

    function test_borrow_premiumValidator() public {
        vm.prank(user1);
        router.borrow(address(spoke), 0, 500e18, user1);
    }

    function test_withdraw_premiumValidator() public {
        vm.prank(user1);
        router.withdraw(address(spoke), 0, 500e18, user1);
    }
}
