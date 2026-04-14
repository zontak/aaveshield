// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title AaveShieldMath
/// @notice Math utilities for AaveShield modules: EMA, deviation, median, safe arithmetic
library AaveShieldMath {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant BPS_BASE = 10000;

    /// @notice Compute Exponential Moving Average with time-weighted alpha
    /// @param currentEma Current EMA value (WAD-scaled)
    /// @param newValue New observation value (WAD-scaled)
    /// @param alpha Smoothing factor in WAD (e.g., 0.1e18 = 10%)
    /// @return Updated EMA value (WAD-scaled)
    function ema(uint256 currentEma, uint256 newValue, uint256 alpha) internal pure returns (uint256) {
        if (currentEma == 0) return newValue;
        // EMA = alpha * newValue + (1 - alpha) * currentEma
        return (alpha * newValue + (WAD - alpha) * currentEma) / WAD;
    }

    /// @notice Compute time-weighted alpha for EMA based on elapsed time
    /// @param elapsed Seconds since last update
    /// @param halfLife Half-life in seconds (e.g., 3600 for 1-hour half-life)
    /// @return alpha Smoothing factor in WAD
    function timeWeightedAlpha(uint256 elapsed, uint256 halfLife) internal pure returns (uint256) {
        if (elapsed == 0) return 0;
        if (elapsed >= halfLife) return WAD / 2; // Cap at 50%
        // Linear approximation: alpha = elapsed / (2 * halfLife)
        // Good enough for security checks; avoids exp() gas cost
        return (elapsed * WAD) / (2 * halfLife);
    }

    /// @notice Compute deviation between two values in BPS
    /// @param a First value
    /// @param b Second value
    /// @return Deviation in BPS (always positive)
    function deviationBps(uint256 a, uint256 b) internal pure returns (uint256) {
        if (a == 0 && b == 0) return 0;
        uint256 base = a > b ? a : b;
        uint256 diff = a > b ? a - b : b - a;
        return (diff * BPS_BASE) / base;
    }

    /// @notice Compute median of three values
    /// @return The middle value
    function medianOfThree(uint256 a, uint256 b, uint256 c) internal pure returns (uint256) {
        if ((a >= b && a <= c) || (a <= b && a >= c)) return a;
        if ((b >= a && b <= c) || (b <= a && b >= c)) return b;
        return c;
    }

    /// @notice Safe addition for uint128 with overflow check
    function safeAdd128(uint128 a, uint128 b) internal pure returns (uint128) {
        uint128 c = a + b;
        require(c >= a, "uint128 overflow");
        return c;
    }

    /// @notice Safe subtraction for uint128 with underflow check
    function safeSub128(uint128 a, uint128 b) internal pure returns (uint128) {
        require(a >= b, "uint128 underflow");
        return a - b;
    }

    /// @notice Absolute value of int256
    function abs(int256 x) internal pure returns (uint256) {
        return x >= 0 ? uint256(x) : uint256(-x);
    }

    /// @notice Clamp a uint256 to a maximum value
    function clamp(uint256 value, uint256 max) internal pure returns (uint256) {
        return value > max ? max : value;
    }

    /// @notice Multiply then divide with full precision (avoids intermediate overflow)
    function mulDiv(uint256 a, uint256 b, uint256 denominator) internal pure returns (uint256) {
        require(denominator > 0, "division by zero");
        uint256 result;
        /// @solidity memory-safe-assembly
        assembly {
            let mm := mulmod(a, b, not(0))
            let prod0 := mul(a, b)
            let prod1 := sub(sub(mm, prod0), lt(mm, prod0))
            if iszero(prod1) {
                result := div(prod0, denominator)
            }
            if prod1 {
                // Ensure result fits in 256 bits
                if iszero(gt(denominator, prod1)) {
                    revert(0, 0)
                }
                let remainder := mulmod(a, b, denominator)
                prod1 := sub(prod1, gt(remainder, prod0))
                prod0 := sub(prod0, remainder)
                let twos := and(sub(0, denominator), denominator)
                denominator := div(denominator, twos)
                prod0 := div(prod0, twos)
                twos := add(div(sub(0, twos), twos), 1)
                prod0 := or(prod0, mul(prod1, twos))
                let inv := xor(mul(3, denominator), 2)
                inv := mul(inv, sub(2, mul(denominator, inv)))
                inv := mul(inv, sub(2, mul(denominator, inv)))
                inv := mul(inv, sub(2, mul(denominator, inv)))
                inv := mul(inv, sub(2, mul(denominator, inv)))
                inv := mul(inv, sub(2, mul(denominator, inv)))
                inv := mul(inv, sub(2, mul(denominator, inv)))
                result := mul(prod0, inv)
            }
        }
        return result;
    }
}
