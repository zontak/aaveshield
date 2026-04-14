// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import {AaveShieldMath} from "../../src/libraries/AaveShieldMath.sol";

contract AaveShieldMathTest is Test {
    using AaveShieldMath for uint256;
    using AaveShieldMath for int256;

    // ──────────────────────────────────────────
    // EMA
    // ──────────────────────────────────────────

    function test_ema_firstObservation() public pure {
        uint256 result = AaveShieldMath.ema(0, 100e18, 0.1e18);
        assertEq(result, 100e18); // First observation = set directly
    }

    function test_ema_smoothing() public pure {
        uint256 currentEma = 100e18;
        uint256 newValue = 200e18;
        uint256 alpha = 0.1e18; // 10%
        uint256 result = AaveShieldMath.ema(currentEma, newValue, alpha);
        // EMA = 0.1 * 200 + 0.9 * 100 = 20 + 90 = 110
        assertEq(result, 110e18);
    }

    function test_ema_fullAlpha() public pure {
        uint256 result = AaveShieldMath.ema(100e18, 200e18, 1e18);
        // alpha=1.0: EMA = 1.0 * 200 + 0.0 * 100 = 200
        assertEq(result, 200e18);
    }

    function test_ema_zeroAlpha() public pure {
        uint256 result = AaveShieldMath.ema(100e18, 200e18, 0);
        // alpha=0: EMA = 0 * 200 + 1.0 * 100 = 100
        assertEq(result, 100e18);
    }

    // ──────────────────────────────────────────
    // Time-weighted Alpha
    // ──────────────────────────────────────────

    function test_timeWeightedAlpha_zero() public pure {
        uint256 alpha = AaveShieldMath.timeWeightedAlpha(0, 3600);
        assertEq(alpha, 0);
    }

    function test_timeWeightedAlpha_halfLife() public pure {
        uint256 alpha = AaveShieldMath.timeWeightedAlpha(3600, 3600);
        assertEq(alpha, 0.5e18); // Capped at 50%
    }

    function test_timeWeightedAlpha_overHalfLife() public pure {
        uint256 alpha = AaveShieldMath.timeWeightedAlpha(7200, 3600);
        assertEq(alpha, 0.5e18); // Still capped at 50%
    }

    function test_timeWeightedAlpha_half() public pure {
        uint256 alpha = AaveShieldMath.timeWeightedAlpha(1800, 3600);
        // 1800 / (2 * 3600) = 0.25
        assertEq(alpha, 0.25e18);
    }

    // ──────────────────────────────────────────
    // Deviation BPS
    // ──────────────────────────────────────────

    function test_deviationBps_equal() public pure {
        assertEq(AaveShieldMath.deviationBps(100, 100), 0);
    }

    function test_deviationBps_bothZero() public pure {
        assertEq(AaveShieldMath.deviationBps(0, 0), 0);
    }

    function test_deviationBps_10percent() public pure {
        // 100 vs 110 → 10/110 = ~909 BPS
        assertEq(AaveShieldMath.deviationBps(100, 110), 909);
    }

    function test_deviationBps_symmetric() public pure {
        assertEq(AaveShieldMath.deviationBps(100, 110), AaveShieldMath.deviationBps(110, 100));
    }

    // ──────────────────────────────────────────
    // Median of Three
    // ──────────────────────────────────────────

    function test_medianOfThree_sorted() public pure {
        assertEq(AaveShieldMath.medianOfThree(1, 2, 3), 2);
    }

    function test_medianOfThree_reversed() public pure {
        assertEq(AaveShieldMath.medianOfThree(3, 2, 1), 2);
    }

    function test_medianOfThree_mixed() public pure {
        assertEq(AaveShieldMath.medianOfThree(3, 1, 2), 2);
    }

    function test_medianOfThree_firstIsMedian() public pure {
        assertEq(AaveShieldMath.medianOfThree(2, 1, 3), 2);
    }

    function test_medianOfThree_lastIsMedian() public pure {
        assertEq(AaveShieldMath.medianOfThree(1, 3, 2), 2);
    }

    // ──────────────────────────────────────────
    // Safe arithmetic
    // ──────────────────────────────────────────

    function test_safeAdd128() public pure {
        assertEq(AaveShieldMath.safeAdd128(100, 200), 300);
    }

    function test_safeAdd128_overflow_reverts() public {
        // Solidity 0.8+ panics on overflow before our require check
        vm.expectRevert();
        this.externalSafeAdd128(type(uint128).max, 1);
    }

    function externalSafeAdd128(uint128 a, uint128 b) external pure returns (uint128) {
        return AaveShieldMath.safeAdd128(a, b);
    }

    function test_safeSub128() public pure {
        assertEq(AaveShieldMath.safeSub128(200, 100), 100);
    }

    function test_safeSub128_underflow_reverts() public {
        vm.expectRevert("uint128 underflow");
        this.externalSafeSub128(100, 200);
    }

    function externalSafeSub128(uint128 a, uint128 b) external pure returns (uint128) {
        return AaveShieldMath.safeSub128(a, b);
    }

    // ──────────────────────────────────────────
    // Abs
    // ──────────────────────────────────────────

    function test_abs_positive() public pure {
        assertEq(AaveShieldMath.abs(int256(42)), 42);
    }

    function test_abs_negative() public pure {
        assertEq(AaveShieldMath.abs(int256(-42)), 42);
    }

    function test_abs_zero() public pure {
        assertEq(AaveShieldMath.abs(int256(0)), 0);
    }

    // ──────────────────────────────────────────
    // Clamp
    // ──────────────────────────────────────────

    function test_clamp_belowMax() public pure {
        assertEq(AaveShieldMath.clamp(50, 100), 50);
    }

    function test_clamp_aboveMax() public pure {
        assertEq(AaveShieldMath.clamp(150, 100), 100);
    }

    function test_clamp_atMax() public pure {
        assertEq(AaveShieldMath.clamp(100, 100), 100);
    }

    // ──────────────────────────────────────────
    // MulDiv
    // ──────────────────────────────────────────

    function test_mulDiv_simple() public pure {
        assertEq(AaveShieldMath.mulDiv(10, 20, 5), 40);
    }

    function test_mulDiv_largeNumbers() public pure {
        // Test with large numbers that would overflow uint256 in intermediate multiplication
        uint256 a = type(uint128).max;
        uint256 b = type(uint128).max;
        uint256 result = AaveShieldMath.mulDiv(a, b, a);
        assertEq(result, b);
    }

    function test_mulDiv_divisionByZero_reverts() public {
        vm.expectRevert("division by zero");
        this.externalMulDiv(10, 20, 0);
    }

    function externalMulDiv(uint256 a, uint256 b, uint256 d) external pure returns (uint256) {
        return AaveShieldMath.mulDiv(a, b, d);
    }

    // ──────────────────────────────────────────
    // MulDiv 512-bit Overflow Branch (lines 87-107)
    // ──────────────────────────────────────────

    function test_mulDiv_512bit_overflow_path() public pure {
        // a * b overflows 256 bits → enters the 512-bit computation branch
        // 2^200 * 2^100 = 2^300 (overflows 256), denominator = 2^200, result = 2^100
        uint256 a = 1 << 200;
        uint256 b = 1 << 100;
        uint256 denom = 1 << 200;
        assertEq(AaveShieldMath.mulDiv(a, b, denom), 1 << 100);
    }

    function test_mulDiv_512bit_maxTimesTwo() public pure {
        // type(uint256).max * 2 overflows. denom = type(uint256).max → result = 2
        uint256 a = type(uint256).max;
        uint256 b = 2;
        uint256 denom = type(uint256).max;
        assertEq(AaveShieldMath.mulDiv(a, b, denom), 2);
    }

    function test_mulDiv_512bit_maxTimesThree() public pure {
        uint256 a = type(uint256).max;
        uint256 b = 3;
        uint256 denom = type(uint256).max;
        assertEq(AaveShieldMath.mulDiv(a, b, denom), 3);
    }

    function test_mulDiv_512bit_resultOverflow_reverts() public {
        // a * b / denom overflows 256 bits → revert
        // max * max / 1 → prod1 > 0, denominator (1) <= prod1 → revert
        vm.expectRevert();
        this.externalMulDiv(type(uint256).max, type(uint256).max, 1);
    }

    function test_mulDiv_512bit_denomEqualsProd() public pure {
        // 2^128 * 2^128 = 2^256 (overflows). denom = 2^128 * 2^128 won't fit.
        // Use: max * 2 / (max * 2) ≈ 1, but denominator can't be max*2.
        // Instead: (2^128) * (2^128) / (2^128) = 2^128
        uint256 a = 1 << 128;
        uint256 b = 1 << 128;
        uint256 denom = 1 << 128;
        // a * b = 2^256 (overflows). result = 2^128.
        assertEq(AaveShieldMath.mulDiv(a, b, denom), 1 << 128);
    }

    function test_mulDiv_512bit_oddDenominator() public pure {
        // Use odd denominator to exercise the twos/inverse computation differently
        uint256 a = type(uint256).max;
        uint256 b = 7;
        uint256 denom = type(uint256).max;
        assertEq(AaveShieldMath.mulDiv(a, b, denom), 7);
    }

    function test_mulDiv_512bit_largeDenominator() public pure {
        // Large denominator, large numerators
        uint256 a = (1 << 200) + 1;
        uint256 b = (1 << 100) + 1;
        // a*b overflows 256 bits
        uint256 denom = (1 << 200);
        // result ≈ 2^100 + small remainder
        uint256 result = AaveShieldMath.mulDiv(a, b, denom);
        assertTrue(result > 0);
        assertTrue(result >= (1 << 100));
    }

    function test_mulDiv_noOverflow_simple() public pure {
        // Simple case: no overflow path
        assertEq(AaveShieldMath.mulDiv(100, 200, 50), 400);
    }

    function test_mulDiv_noOverflow_oneZero() public pure {
        assertEq(AaveShieldMath.mulDiv(0, type(uint256).max, 1), 0);
    }
}
