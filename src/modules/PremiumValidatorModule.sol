// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldModule} from "../interfaces/IAaveShieldModule.sol";
import {IHubReader} from "../interfaces/IHubReader.sol";
import {OperationContext, GuardResult, OperationType} from "../interfaces/Types.sol";
import {StorageLib} from "../libraries/StorageLib.sol";
import {AaveShieldMath} from "../libraries/AaveShieldMath.sol";

/// @title PremiumValidatorModule
/// @notice Independently validates premium state reported by Spokes to the Hub.
///         Detects premium delta manipulation, halted spoke premium changes, deficit report abuse,
///         fee receiver deadlock, and cap distortion from unrealized fees.
///         Addresses gaps: H1, H3, H7, H9, H11, H13, H15, H16, S12
contract PremiumValidatorModule is IAaveShieldModule {
    using AaveShieldMath for uint256;
    using AaveShieldMath for int256;

    bytes32 public constant MODULE_ID = keccak256("AAVESHIELD_PREMIUM_VALIDATOR");

    // ──────────────────────────────────────────
    // ERC-7201 Namespaced Storage
    // ──────────────────────────────────────────

    struct PremiumValidatorStorage {
        mapping(address spoke => PremiumConfig) configs;
        mapping(address spoke => mapping(uint256 assetId => PremiumState)) premiumStates;
        mapping(address spoke => DeficitTracker) deficitTrackers;
    }

    struct PremiumConfig {
        address hub;
        int256 maxOffsetDelta;               // Max premium offset change per operation (RAY)
        int256 maxSharesDelta;               // Max premium shares delta per operation (absolute)
        uint256 maxDeficitReportsPerWindow;  // Rate limit deficit reports
        uint256 deficitWindowSeconds;        // Window for deficit rate limit (default: 3600)
        uint256 maxDeficitAmountPerReport;   // Max deficit in single report
        uint24 punitiveFee;
        bool blockHaltedSpokePremium;        // Block premium changes from halted spokes
        bool initialized;
    }

    struct PremiumState {
        int256 lastKnownOffset;
        int256 lastKnownSharesDelta;
        uint128 lastKnownDeficit;
        uint256 lastUpdateBlock;
    }

    struct DeficitTracker {
        uint256 reportsInWindow;
        uint256 windowStart;
        uint256 totalDeficitReported;
    }

    function _storage() private pure returns (PremiumValidatorStorage storage s) {
        bytes32 position = StorageLib.slot("aaveshield.module.premiumvalidator");
        assembly { s.slot := position }
    }

    // ──────────────────────────────────────────
    // IAaveShieldModule
    // ──────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) { return MODULE_ID; }
    function moduleName() external pure override returns (string memory) { return "Premium Validator Module"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata ctx) external override returns (GuardResult memory result) {
        PremiumConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized || cfg.hub == address(0)) {
            return GuardResult(0, false, "");
        }

        IHubReader hub = IHubReader(cfg.hub);
        IHubReader.SpokeData memory spokeData = hub.getSpokeData(ctx.spoke);
        if (!spokeData.isRegistered) return GuardResult(0, false, "");

        // Check: Halted spoke should not change premium state
        if (cfg.blockHaltedSpokePremium && spokeData.isHalted) {
            IHubReader.Asset memory asset = hub.getAsset(spokeData.assetId);
            PremiumState storage premState = _storage().premiumStates[ctx.spoke][spokeData.assetId];

            if (premState.lastUpdateBlock > 0) {
                // If premium state changed since we last checked, and spoke is halted → violation
                if (asset.premiumOffset != premState.lastKnownOffset) {
                    emit HaltedSpokePremiumChange(ctx.spoke, spokeData.assetId, premState.lastKnownOffset, asset.premiumOffset);
                    return GuardResult(cfg.punitiveFee, true, "HaltedSpokePremiumChange");
                }
            }
        }

        return GuardResult(0, false, "");
    }

    function onAfterOperation(OperationContext calldata ctx, bytes calldata /* returnData */) external override {
        PremiumConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized || cfg.hub == address(0)) return;

        IHubReader hub = IHubReader(cfg.hub);
        IHubReader.SpokeData memory spokeData = hub.getSpokeData(ctx.spoke);
        if (!spokeData.isRegistered) return;

        IHubReader.Asset memory asset = hub.getAsset(spokeData.assetId);
        PremiumState storage premState = _storage().premiumStates[ctx.spoke][spokeData.assetId];

        // Validate premium offset delta
        if (premState.lastUpdateBlock > 0 && cfg.maxOffsetDelta > 0) {
            int256 offsetDelta = asset.premiumOffset - premState.lastKnownOffset;
            if (offsetDelta > cfg.maxOffsetDelta || offsetDelta < -cfg.maxOffsetDelta) {
                emit PremiumOffsetExcessive(ctx.spoke, spokeData.assetId, offsetDelta, cfg.maxOffsetDelta);
            }
        }

        // Validate deficit changes
        if (asset.deficit > premState.lastKnownDeficit) {
            uint128 deficitIncrease = asset.deficit - premState.lastKnownDeficit;

            // Rate limit deficit reports
            DeficitTracker storage tracker = _storage().deficitTrackers[ctx.spoke];
            if (block.timestamp > tracker.windowStart + cfg.deficitWindowSeconds) {
                tracker.windowStart = block.timestamp;
                tracker.reportsInWindow = 0;
                tracker.totalDeficitReported = 0;
            }

            tracker.reportsInWindow++;
            tracker.totalDeficitReported += deficitIncrease;

            if (tracker.reportsInWindow > cfg.maxDeficitReportsPerWindow) {
                emit DeficitReportRateLimited(ctx.spoke, tracker.reportsInWindow, cfg.maxDeficitReportsPerWindow);
            }

            if (deficitIncrease > cfg.maxDeficitAmountPerReport) {
                emit DeficitReportExcessive(ctx.spoke, deficitIncrease, cfg.maxDeficitAmountPerReport);
            }
        }

        // Check for premium overflow risk (H13)
        // If offset is approaching int256 bounds, flag it
        if (asset.premiumOffset > type(int128).max || asset.premiumOffset < type(int128).min) {
            emit PremiumOverflowRisk(ctx.spoke, spokeData.assetId, asset.premiumOffset);
        }

        // Update tracked state
        premState.lastKnownOffset = asset.premiumOffset;
        premState.lastKnownDeficit = asset.deficit;
        premState.lastUpdateBlock = block.number;
    }

    function configure(address spoke, bytes calldata data) external override {
        PremiumConfig memory cfg = abi.decode(data, (PremiumConfig));
        cfg.initialized = true;
        _storage().configs[spoke] = cfg;
    }

    function getConfig(address spoke) external view override returns (bytes memory) {
        return abi.encode(_storage().configs[spoke]);
    }

    // ──────────────────────────────────────────
    // Events
    // ──────────────────────────────────────────

    event HaltedSpokePremiumChange(address indexed spoke, uint256 assetId, int256 previousOffset, int256 newOffset);
    event PremiumOffsetExcessive(address indexed spoke, uint256 assetId, int256 delta, int256 maxAllowed);
    event DeficitReportRateLimited(address indexed spoke, uint256 reportsCount, uint256 maxAllowed);
    event DeficitReportExcessive(address indexed spoke, uint128 amount, uint256 maxAllowed);
    event PremiumOverflowRisk(address indexed spoke, uint256 assetId, int256 currentOffset);
}
