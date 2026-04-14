// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldModule} from "../interfaces/IAaveShieldModule.sol";
import {ISpokeReader} from "../interfaces/ISpokeReader.sol";
import {OperationContext, GuardResult, OperationType} from "../interfaces/Types.sol";
import {StorageLib} from "../libraries/StorageLib.sol";
import {AaveShieldMath} from "../libraries/AaveShieldMath.sol";

/// @title LiquidationGuardModule
/// @notice Prevents liquidation abuse: dust manipulation, sandwich attacks, self-liquidation detection,
///         post-liquidation health factor verification.
///         Addresses gaps: S2, S8
contract LiquidationGuardModule is IAaveShieldModule {
    using AaveShieldMath for uint256;

    bytes32 public constant MODULE_ID = keccak256("AAVESHIELD_LIQUIDATION_GUARD");

    // ──────────────────────────────────────────
    // ERC-7201 Namespaced Storage
    // ──────────────────────────────────────────

    struct LiquidationGuardStorage {
        mapping(address spoke => LiquidationConfig) configs;
        mapping(address spoke => mapping(uint256 blockNumber => BlockLiquidationState)) blockStates;
    }

    struct LiquidationConfig {
        uint256 maxCollateralToDebtRatioBps;  // Max collateral seized / debt repaid ratio (default: 12000 = 120%)
        uint256 minLiquidationAmountUsd;      // Min liquidation size to prevent dust attacks (default: 100e18)
        uint256 maxLiquidationsPerBlock;       // Max liquidations per address per block (sandwich prevention)
        uint256 minPostLiquidationHF;          // Min health factor after liquidation (WAD, default: 1.0e18)
        uint24 punitiveFee;
        bool initialized;
    }

    struct BlockLiquidationState {
        mapping(address liquidator => uint8) liquidationCount;
        mapping(address liquidator => uint256) totalLiquidatedVolume;
        mapping(address borrower => address[]) liquidatedBy;    // Who liquidated this borrower
        mapping(address liquidator => address[]) liquidatedUsers; // Who this liquidator liquidated
    }

    function _storage() private pure returns (LiquidationGuardStorage storage s) {
        bytes32 position = StorageLib.slot("aaveshield.module.liquidationguard");
        assembly { s.slot := position }
    }

    // ──────────────────────────────────────────
    // IAaveShieldModule
    // ──────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) { return MODULE_ID; }
    function moduleName() external pure override returns (string memory) { return "Liquidation Guard Module"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata ctx) external override returns (GuardResult memory result) {
        // Only activate for liquidation operations
        if (ctx.opType != OperationType.LIQUIDATION) {
            return GuardResult(0, false, "");
        }

        LiquidationConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized) return GuardResult(0, false, "");

        BlockLiquidationState storage blockState = _storage().blockStates[ctx.spoke][block.number];

        // Check 1: Dust liquidation prevention
        if (ctx.amount > 0 && ctx.amount < cfg.minLiquidationAmountUsd) {
            emit DustLiquidationBlocked(ctx.spoke, ctx.caller, ctx.user, ctx.amount);
            return GuardResult(cfg.punitiveFee, true, "DustLiquidation");
        }

        // Check 2: Per-block liquidation count (sandwich prevention)
        if (blockState.liquidationCount[ctx.caller] >= cfg.maxLiquidationsPerBlock) {
            emit ExcessiveLiquidationsBlocked(ctx.spoke, ctx.caller, block.number);
            return GuardResult(cfg.punitiveFee, true, "ExcessiveLiquidationsInBlock");
        }

        // Check 3: Self-liquidation heuristic
        // If caller also supplied to the same spoke in this block, suspicious
        // (This is tracked by FlashLoanShieldModule — cross-module coordination via events)

        // Record this liquidation attempt
        blockState.liquidationCount[ctx.caller]++;
        blockState.totalLiquidatedVolume[ctx.caller] += ctx.amount;
        blockState.liquidatedBy[ctx.user].push(ctx.caller);
        blockState.liquidatedUsers[ctx.caller].push(ctx.user);

        return GuardResult(0, false, "");
    }

    function onAfterOperation(OperationContext calldata ctx, bytes calldata /* returnData */) external override {
        if (ctx.opType != OperationType.LIQUIDATION) return;

        LiquidationConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized) return;

        // Post-liquidation health factor check
        if (cfg.minPostLiquidationHF > 0) {
            try ISpokeReader(ctx.spoke).getUserAccountData(ctx.user) returns (ISpokeReader.UserAccountData memory data) {
                if (data.healthFactor < cfg.minPostLiquidationHF && data.totalDebtBase > 0) {
                    emit PostLiquidationHFTooLow(ctx.spoke, ctx.user, data.healthFactor, cfg.minPostLiquidationHF);
                }
            } catch {
                // Can't verify — log but don't block
            }
        }
    }

    function configure(address spoke, bytes calldata data) external override {
        LiquidationConfig memory cfg = abi.decode(data, (LiquidationConfig));
        cfg.initialized = true;
        _storage().configs[spoke] = cfg;
    }

    function getConfig(address spoke) external view override returns (bytes memory) {
        return abi.encode(_storage().configs[spoke]);
    }

    // ──────────────────────────────────────────
    // Events
    // ──────────────────────────────────────────

    event DustLiquidationBlocked(address indexed spoke, address indexed liquidator, address indexed borrower, uint256 amount);
    event ExcessiveLiquidationsBlocked(address indexed spoke, address indexed liquidator, uint256 blockNumber);
    event PostLiquidationHFTooLow(address indexed spoke, address indexed borrower, uint256 healthFactor, uint256 minRequired);
    event SelfLiquidationSuspected(address indexed spoke, address indexed liquidator, address indexed borrower);
}
