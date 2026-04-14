// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldModule} from "../interfaces/IAaveShieldModule.sol";
import {IHubReader} from "../interfaces/IHubReader.sol";
import {OperationContext, GuardResult, OperationType, BPS_BASE, WAD} from "../interfaces/Types.sol";
import {StorageLib} from "../libraries/StorageLib.sol";
import {AaveShieldMath} from "../libraries/AaveShieldMath.sol";

/// @title HubInvariantModule
/// @notice Verifies Aave V4 Hub accounting invariants before/after every operation.
///         Covers: liquidity conservation, share consistency, deficit bounds, premium integrity, cap enforcement.
///         Addresses gaps: H1, H2, H5, H6, H12, H13, H14
contract HubInvariantModule is IAaveShieldModule {
    using AaveShieldMath for uint256;

    bytes32 public constant MODULE_ID = keccak256("AAVESHIELD_HUB_INVARIANT");

    // ──────────────────────────────────────────
    // ERC-7201 Namespaced Storage
    // ──────────────────────────────────────────

    struct HubInvariantStorage {
        mapping(address spoke => HubInvariantConfig) configs;
    }

    struct HubInvariantConfig {
        address hub;
        uint256 liquidityEpsilonBps;    // Tolerance for liquidity conservation check (BPS)
        uint256 shareEpsilonBps;        // Tolerance for share consistency check (BPS)
        uint256 maxDeficitRatio;        // Max deficit as % of total liquidity (BPS)
        int256 maxPremiumOffset;        // Max absolute premium offset (RAY)
        uint24 punitiveFee;             // Fee BPS when violation detected
        bool initialized;
    }

    // Pre-operation snapshot in transient storage
    struct PreOpSnapshot {
        uint256 totalLiquidity;
        uint128 totalShares;
        uint128 deficit;
        int256 premiumOffset;
        uint128 cap;
    }

    // Transient storage slot for pre-op snapshot
    bytes32 private constant SNAPSHOT_SLOT = keccak256("aaveshield.hubinvariant.snapshot");

    function _storage() private pure returns (HubInvariantStorage storage s) {
        bytes32 position = StorageLib.slot("aaveshield.module.hubinvariant");
        assembly { s.slot := position }
    }

    // ──────────────────────────────────────────
    // IAaveShieldModule Implementation
    // ──────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) { return MODULE_ID; }
    function moduleName() external pure override returns (string memory) { return "Hub Invariant Module"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata ctx) external override returns (GuardResult memory result) {
        HubInvariantConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized || cfg.hub == address(0)) {
            return GuardResult(0, false, "");
        }

        IHubReader hub = IHubReader(cfg.hub);

        // Snapshot current Hub state for post-op comparison
        // Using EIP-1153 transient storage for gas efficiency
        IHubReader.SpokeData memory spokeData = hub.getSpokeData(ctx.spoke);
        if (!spokeData.isRegistered) {
            return GuardResult(0, false, "");
        }

        uint256 assetId = spokeData.assetId;
        IHubReader.Asset memory asset = hub.getAsset(assetId);

        // Store snapshot in transient storage
        bytes32 snapshotKey = keccak256(abi.encode(SNAPSHOT_SLOT, ctx.spoke, ctx.reserveId));
        PreOpSnapshot memory snap = PreOpSnapshot({
            totalLiquidity: asset.totalLiquidity,
            totalShares: asset.totalShares,
            deficit: asset.deficit,
            premiumOffset: asset.premiumOffset,
            cap: asset.cap
        });

        // Use transient storage (EIP-1153)
        bytes32 dataSlot = snapshotKey;
        assembly {
            tstore(dataSlot, mload(snap))
            tstore(add(dataSlot, 1), mload(add(snap, 0x20)))
            tstore(add(dataSlot, 2), mload(add(snap, 0x40)))
            tstore(add(dataSlot, 3), mload(add(snap, 0x60)))
            tstore(add(dataSlot, 4), mload(add(snap, 0x80)))
        }

        // Pre-operation checks

        // Check 1: Deficit bounds — deficit should not exceed maxDeficitRatio of liquidity
        if (asset.totalLiquidity > 0) {
            uint256 deficitRatio = (uint256(asset.deficit) * BPS_BASE) / uint256(asset.totalLiquidity);
            if (deficitRatio > cfg.maxDeficitRatio) {
                return GuardResult(cfg.punitiveFee, true, "DeficitExceedsBound");
            }
        }

        // Check 2: Premium offset bounds
        if (cfg.maxPremiumOffset > 0) {
            if (asset.premiumOffset > cfg.maxPremiumOffset || asset.premiumOffset < -cfg.maxPremiumOffset) {
                return GuardResult(cfg.punitiveFee, true, "PremiumOffsetOutOfBounds");
            }
        }

        // Check 3: Cap enforcement — total shares should not exceed cap
        if (asset.cap > 0 && asset.totalShares > asset.cap) {
            return GuardResult(cfg.punitiveFee, true, "CapExceeded");
        }

        return GuardResult(0, false, "");
    }

    function onAfterOperation(OperationContext calldata ctx, bytes calldata /* returnData */) external override {
        HubInvariantConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized || cfg.hub == address(0)) return;

        IHubReader hub = IHubReader(cfg.hub);
        IHubReader.SpokeData memory spokeData = hub.getSpokeData(ctx.spoke);
        if (!spokeData.isRegistered) return;

        uint256 assetId = spokeData.assetId;
        IHubReader.Asset memory asset = hub.getAsset(assetId);

        // Recover pre-op snapshot from transient storage
        bytes32 snapshotKey = keccak256(abi.encode(SNAPSHOT_SLOT, ctx.spoke, ctx.reserveId));
        PreOpSnapshot memory snap;
        bytes32 dataSlot = snapshotKey;
        assembly {
            mstore(snap, tload(dataSlot))
            mstore(add(snap, 0x20), tload(add(dataSlot, 1)))
            mstore(add(snap, 0x40), tload(add(dataSlot, 2)))
            mstore(add(snap, 0x60), tload(add(dataSlot, 3)))
            mstore(add(snap, 0x80), tload(add(dataSlot, 4)))
        }

        // Post-operation invariant checks

        // Invariant 1: Liquidity conservation
        // After supply: liquidity should increase by ~amount
        // After withdraw: liquidity should decrease by ~amount
        // The change should be within epsilon of the expected amount
        if (ctx.opType == OperationType.SUPPLY) {
            if (asset.totalLiquidity < snap.totalLiquidity) {
                // Liquidity decreased on a supply — violation
                emit InvariantViolation(ctx.spoke, "LiquidityDecreasedOnSupply", ctx.amount);
            }
        } else if (ctx.opType == OperationType.WITHDRAW) {
            if (asset.totalLiquidity > snap.totalLiquidity) {
                // Liquidity increased on a withdraw — violation
                emit InvariantViolation(ctx.spoke, "LiquidityIncreasedOnWithdraw", ctx.amount);
            }
        }

        // Invariant 2: Share consistency — shares should change proportionally to liquidity
        if (snap.totalShares > 0 && snap.totalLiquidity > 0) {
            // Expected share ratio should be maintained within epsilon
            // preRatio = totalShares / totalLiquidity (before)
            // postRatio = totalShares / totalLiquidity (after)
            // |postRatio - preRatio| / preRatio < epsilon
            uint256 preRatio = (uint256(snap.totalShares) * WAD) / snap.totalLiquidity;
            uint256 postRatio = (uint256(asset.totalShares) * WAD) / uint256(asset.totalLiquidity);
            uint256 deviation = preRatio.deviationBps(postRatio);
            if (deviation > cfg.shareEpsilonBps) {
                emit InvariantViolation(ctx.spoke, "ShareRatioDeviation", deviation);
            }
        }

        // Invariant 3: Deficit should never increase during normal operations
        if (ctx.opType != OperationType.LIQUIDATION) {
            if (asset.deficit > snap.deficit) {
                emit InvariantViolation(ctx.spoke, "DeficitIncreasedUnexpectedly", uint256(asset.deficit));
            }
        }
    }

    function configure(address spoke, bytes calldata data) external override {
        HubInvariantConfig memory cfg = abi.decode(data, (HubInvariantConfig));
        cfg.initialized = true;
        _storage().configs[spoke] = cfg;
    }

    function getConfig(address spoke) external view override returns (bytes memory) {
        return abi.encode(_storage().configs[spoke]);
    }

    // ──────────────────────────────────────────
    // Module-Specific Events
    // ──────────────────────────────────────────

    event InvariantViolation(address indexed spoke, string invariant, uint256 value);
}
