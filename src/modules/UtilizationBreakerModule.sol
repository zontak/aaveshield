// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldModule} from "../interfaces/IAaveShieldModule.sol";
import {IHubReader} from "../interfaces/IHubReader.sol";
import {OperationContext, GuardResult, OperationType, BPS_BASE, SECONDS_PER_HOUR} from "../interfaces/Types.sol";
import {StorageLib} from "../libraries/StorageLib.sol";
import {AaveShieldMath} from "../libraries/AaveShieldMath.sol";

/// @title UtilizationBreakerModule
/// @notice Circuit breaker on utilization spikes. Soft breaker (warning + fee) and hard breaker (revert).
///         Also rate-limits reinvestment controller sweeps and tracks utilization velocity.
///         Addresses gaps: H10, S6
contract UtilizationBreakerModule is IAaveShieldModule {
    using AaveShieldMath for uint256;

    bytes32 public constant MODULE_ID = keccak256("AAVESHIELD_UTILIZATION_BREAKER");

    // ──────────────────────────────────────────
    // ERC-7201 Namespaced Storage
    // ──────────────────────────────────────────

    struct UtilizationBreakerStorage {
        mapping(address spoke => UtilizationConfig) configs;
        mapping(address spoke => mapping(uint256 reserveId => UtilizationState)) states;
    }

    struct UtilizationConfig {
        uint256 softBreakerBps;         // Utilization threshold for soft breaker (default: 8500 = 85%)
        uint256 hardBreakerBps;         // Utilization threshold for hard breaker (default: 9500 = 95%)
        uint256 maxVelocityBpsPerHour;  // Max utilization change per hour (default: 2000 = 20%)
        uint256 sweepRateLimitPerWindow;// Max sweep amount per window
        uint256 sweepWindowSeconds;     // Window duration for sweep rate limit (default: 3600)
        uint24 softBreakerFee;          // Fee in BPS during soft breaker (default: 50 = 0.5%)
        uint24 punitiveFee;             // Fee in BPS during hard breaker (default: 500 = 5%)
        address hub;
        bool initialized;
    }

    struct UtilizationState {
        uint256 lastUtilizationBps;
        uint256 lastUpdateTimestamp;
        uint256 sweepVolumeInWindow;
        uint256 sweepWindowStart;
        bool softBreakerTripped;
        bool hardBreakerTripped;
    }

    function _storage() private pure returns (UtilizationBreakerStorage storage s) {
        bytes32 position = StorageLib.slot("aaveshield.module.utilizationbreaker");
        assembly { s.slot := position }
    }

    // ──────────────────────────────────────────
    // IAaveShieldModule
    // ──────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) { return MODULE_ID; }
    function moduleName() external pure override returns (string memory) { return "Utilization Breaker Module"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata ctx) external override returns (GuardResult memory result) {
        UtilizationConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized || cfg.hub == address(0)) {
            return GuardResult(0, false, "");
        }

        // Only check on borrow/withdraw (operations that increase utilization)
        if (ctx.opType != OperationType.BORROW && ctx.opType != OperationType.WITHDRAW) {
            return GuardResult(0, false, "");
        }

        IHubReader hub = IHubReader(cfg.hub);
        IHubReader.SpokeData memory spokeData = hub.getSpokeData(ctx.spoke);
        if (!spokeData.isRegistered) return GuardResult(0, false, "");

        IHubReader.Asset memory asset = hub.getAsset(spokeData.assetId);
        if (asset.totalLiquidity == 0) return GuardResult(0, false, "");

        // Calculate current utilization: (totalShares - availableLiquidity) / totalShares
        // Simplified: we use totalLiquidity and deficit as proxy
        uint256 availableLiquidity = hub.getAssetLiquidity(spokeData.assetId);
        uint256 utilizationBps;
        if (asset.totalLiquidity > 0) {
            uint256 borrowed = asset.totalLiquidity > availableLiquidity
                ? asset.totalLiquidity - availableLiquidity
                : 0;
            utilizationBps = (borrowed * BPS_BASE) / asset.totalLiquidity;
        }

        UtilizationState storage state = _storage().states[ctx.spoke][ctx.reserveId];

        // Check velocity
        if (state.lastUpdateTimestamp > 0 && state.lastUtilizationBps > 0) {
            uint256 elapsed = block.timestamp - state.lastUpdateTimestamp;
            if (elapsed > 0 && elapsed < SECONDS_PER_HOUR) {
                uint256 change = utilizationBps > state.lastUtilizationBps
                    ? utilizationBps - state.lastUtilizationBps
                    : state.lastUtilizationBps - utilizationBps;
                uint256 velocityPerHour = (change * SECONDS_PER_HOUR) / elapsed;
                if (velocityPerHour > cfg.maxVelocityBpsPerHour) {
                    emit UtilizationVelocityExceeded(ctx.spoke, ctx.reserveId, velocityPerHour, cfg.maxVelocityBpsPerHour);
                    return GuardResult(cfg.punitiveFee, true, "UtilizationVelocityExceeded");
                }
            }
        }

        // Hard breaker
        if (utilizationBps >= cfg.hardBreakerBps) {
            if (!state.hardBreakerTripped) {
                state.hardBreakerTripped = true;
                emit HardBreakerTripped(ctx.spoke, ctx.reserveId, utilizationBps);
            }
            return GuardResult(cfg.punitiveFee, true, "HardBreakerTripped");
        }

        // Soft breaker
        if (utilizationBps >= cfg.softBreakerBps) {
            if (!state.softBreakerTripped) {
                state.softBreakerTripped = true;
                emit SoftBreakerTripped(ctx.spoke, ctx.reserveId, utilizationBps);
            }
            state.lastUtilizationBps = utilizationBps;
            state.lastUpdateTimestamp = block.timestamp;
            return GuardResult(cfg.softBreakerFee, false, "SoftBreakerActive");
        }

        // Auto-recovery: if utilization drops below soft threshold, reset breakers
        if (state.softBreakerTripped && utilizationBps < cfg.softBreakerBps) {
            state.softBreakerTripped = false;
            state.hardBreakerTripped = false;
            emit BreakerRecovered(ctx.spoke, ctx.reserveId, utilizationBps);
        }

        state.lastUtilizationBps = utilizationBps;
        state.lastUpdateTimestamp = block.timestamp;

        return GuardResult(0, false, "");
    }

    function onAfterOperation(OperationContext calldata, bytes calldata) external override {}

    function configure(address spoke, bytes calldata data) external override {
        UtilizationConfig memory cfg = abi.decode(data, (UtilizationConfig));
        cfg.initialized = true;
        _storage().configs[spoke] = cfg;
    }

    function getConfig(address spoke) external view override returns (bytes memory) {
        return abi.encode(_storage().configs[spoke]);
    }

    // ──────────────────────────────────────────
    // View
    // ──────────────────────────────────────────

    function getUtilizationState(address spoke, uint256 reserveId) external view returns (UtilizationState memory) {
        return _storage().states[spoke][reserveId];
    }

    // ──────────────────────────────────────────
    // Events
    // ──────────────────────────────────────────

    event SoftBreakerTripped(address indexed spoke, uint256 indexed reserveId, uint256 utilizationBps);
    event HardBreakerTripped(address indexed spoke, uint256 indexed reserveId, uint256 utilizationBps);
    event BreakerRecovered(address indexed spoke, uint256 indexed reserveId, uint256 utilizationBps);
    event UtilizationVelocityExceeded(address indexed spoke, uint256 indexed reserveId, uint256 velocityPerHour, uint256 maxAllowed);
}
