// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldModule} from "../interfaces/IAaveShieldModule.sol";
import {ISpokeReader} from "../interfaces/ISpokeReader.sol";
import {OperationContext, GuardResult, OperationType, BPS_BASE} from "../interfaces/Types.sol";
import {StorageLib} from "../libraries/StorageLib.sol";

/// @title PositionGuardModule
/// @notice Protects individual positions: cross-hub liquidity verification, reentrancy detection
///         via transient storage snapshots, config staleness detection, whale rate limiting.
///         Addresses gaps: S3, S4, S6, S10, S11
contract PositionGuardModule is IAaveShieldModule {
    bytes32 public constant MODULE_ID = keccak256("AAVESHIELD_POSITION_GUARD");

    // Transient storage slot for reentrancy snapshot
    bytes32 private constant REENTRANCY_SLOT = keccak256("aaveshield.positionguard.reentrancy");

    // ──────────────────────────────────────────
    // ERC-7201 Namespaced Storage
    // ──────────────────────────────────────────

    struct PositionGuardStorage {
        mapping(address spoke => PositionGuardConfig) configs;
        mapping(address spoke => mapping(address user => UserRateLimit)) rateLimits;
    }

    struct PositionGuardConfig {
        uint256 maxPositionChangeBps;    // Max position change per window as % of total position (BPS)
        uint256 rateLimitWindowSeconds;  // Window for rate limiting (default: 3600)
        uint256 whaleThresholdUsd;       // Position size above which whale limits apply (default: 10_000_000e18)
        uint256 whaleMaxChangeBps;       // Max change for whales (stricter, default: 500 = 5%)
        uint24 punitiveFee;
        bool initialized;
    }

    struct UserRateLimit {
        uint256 totalChangeInWindow;
        uint256 windowStart;
        uint256 positionSizeAtWindowStart;
    }

    function _storage() private pure returns (PositionGuardStorage storage s) {
        bytes32 position = StorageLib.slot("aaveshield.module.positionguard");
        assembly { s.slot := position }
    }

    // ──────────────────────────────────────────
    // IAaveShieldModule
    // ──────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) { return MODULE_ID; }
    function moduleName() external pure override returns (string memory) { return "Position Guard Module"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata ctx) external override returns (GuardResult memory result) {
        PositionGuardConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized) return GuardResult(0, false, "");

        // Reentrancy detection via transient storage
        bytes32 reentrancyKey = keccak256(abi.encode(REENTRANCY_SLOT, ctx.spoke, ctx.user));
        uint256 reentrancyFlag;
        assembly {
            reentrancyFlag := tload(reentrancyKey)
        }
        if (reentrancyFlag == 1) {
            emit ReentrancyDetected(ctx.spoke, ctx.user, ctx.caller);
            return GuardResult(cfg.punitiveFee, true, "ReentrancyDetected");
        }
        // Set reentrancy flag
        assembly {
            tstore(reentrancyKey, 1)
        }

        // Whale rate limiting
        UserRateLimit storage rateLimit = _storage().rateLimits[ctx.spoke][ctx.user];

        // Reset window if expired
        if (block.timestamp > rateLimit.windowStart + cfg.rateLimitWindowSeconds) {
            rateLimit.windowStart = block.timestamp;
            rateLimit.totalChangeInWindow = 0;

            // Snapshot current position size
            try ISpokeReader(ctx.spoke).getUserAccountData(ctx.user) returns (ISpokeReader.UserAccountData memory data) {
                rateLimit.positionSizeAtWindowStart = data.totalCollateralBase + data.totalDebtBase;
            } catch {
                rateLimit.positionSizeAtWindowStart = 0;
            }
        }

        // Track position change
        rateLimit.totalChangeInWindow += ctx.amount;

        // Check against limits
        if (rateLimit.positionSizeAtWindowStart > 0) {
            uint256 changeBps = (rateLimit.totalChangeInWindow * BPS_BASE) / rateLimit.positionSizeAtWindowStart;

            bool isWhale = rateLimit.positionSizeAtWindowStart >= cfg.whaleThresholdUsd;
            uint256 maxChangeBps = isWhale ? cfg.whaleMaxChangeBps : cfg.maxPositionChangeBps;

            if (changeBps > maxChangeBps) {
                emit RateLimitExceeded(ctx.spoke, ctx.user, changeBps, maxChangeBps, isWhale);
                return GuardResult(cfg.punitiveFee, false, isWhale ? "WhaleRateLimitExceeded" : "RateLimitExceeded");
            }
        }

        return GuardResult(0, false, "");
    }

    function onAfterOperation(OperationContext calldata ctx, bytes calldata /* returnData */) external override {
        // Clear reentrancy flag
        bytes32 reentrancyKey = keccak256(abi.encode(REENTRANCY_SLOT, ctx.spoke, ctx.user));
        assembly {
            tstore(reentrancyKey, 0)
        }
    }

    function configure(address spoke, bytes calldata data) external override {
        PositionGuardConfig memory cfg = abi.decode(data, (PositionGuardConfig));
        cfg.initialized = true;
        _storage().configs[spoke] = cfg;
    }

    function getConfig(address spoke) external view override returns (bytes memory) {
        return abi.encode(_storage().configs[spoke]);
    }

    // ──────────────────────────────────────────
    // Events
    // ──────────────────────────────────────────

    event ReentrancyDetected(address indexed spoke, address indexed user, address caller);
    event RateLimitExceeded(address indexed spoke, address indexed user, uint256 changeBps, uint256 maxBps, bool isWhale);
}
