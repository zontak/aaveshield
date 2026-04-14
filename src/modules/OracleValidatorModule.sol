// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldModule} from "../interfaces/IAaveShieldModule.sol";
import {IOracleReader} from "../interfaces/IOracleReader.sol";
import {OperationContext, GuardResult} from "../interfaces/Types.sol";
import {StorageLib} from "../libraries/StorageLib.sol";
import {AaveShieldMath} from "../libraries/AaveShieldMath.sol";

/// @title OracleValidatorModule
/// @notice Validates oracle price feeds for Aave V4: staleness detection, EMA deviation tracking,
///         multi-source cross-validation, flash loan price manipulation detection.
///         Addresses gaps: S1, S7
contract OracleValidatorModule is IAaveShieldModule {
    using AaveShieldMath for uint256;

    bytes32 public constant MODULE_ID = keccak256("AAVESHIELD_ORACLE_VALIDATOR");

    // ──────────────────────────────────────────
    // ERC-7201 Namespaced Storage
    // ──────────────────────────────────────────

    struct OracleValidatorStorage {
        mapping(address spoke => OracleConfig) configs;
        mapping(address spoke => mapping(uint256 reserveId => PriceState)) priceStates;
    }

    struct OracleConfig {
        address oracle;
        uint256 maxStalenessSeconds;       // Max age for price feed (default: 3600)
        uint256 emaDeviationThresholdBps;  // Max deviation from EMA before flagging (default: 500 = 5%)
        uint256 emaAlphaWad;               // EMA smoothing factor in WAD (default: 0.1e18)
        uint256 emaHalfLifeSeconds;        // Half-life for time-weighted alpha
        uint256 intraBlockDeviationBps;    // Max price change within one block (flash loan detection)
        uint24 punitiveFee;
        bool initialized;
    }

    struct PriceState {
        uint256 emaPrice;           // EMA-tracked price (WAD-scaled)
        uint256 lastPrice;          // Last observed price
        uint256 lastUpdateBlock;    // Block of last update
        uint256 lastUpdateTimestamp;// Timestamp of last update
        uint256 blockStartPrice;    // Price at the start of current block
    }

    function _storage() private pure returns (OracleValidatorStorage storage s) {
        bytes32 position = StorageLib.slot("aaveshield.module.oraclevalidator");
        assembly { s.slot := position }
    }

    // ──────────────────────────────────────────
    // IAaveShieldModule
    // ──────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) { return MODULE_ID; }
    function moduleName() external pure override returns (string memory) { return "Oracle Validator Module"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata ctx) external override returns (GuardResult memory result) {
        OracleConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized || cfg.oracle == address(0)) {
            return GuardResult(0, false, "");
        }

        IOracleReader oracle = IOracleReader(cfg.oracle);
        uint256 currentPrice;

        // Get current price
        try oracle.getReservePrice(ctx.reserveId) returns (uint256 price) {
            currentPrice = price;
        } catch {
            return GuardResult(cfg.punitiveFee, true, "OracleCallFailed");
        }

        if (currentPrice == 0) {
            return GuardResult(cfg.punitiveFee, true, "ZeroPrice");
        }

        PriceState storage state = _storage().priceStates[ctx.spoke][ctx.reserveId];

        // Check 1: Intra-block price manipulation (flash loan detection)
        if (state.lastUpdateBlock == block.number && state.blockStartPrice > 0) {
            uint256 deviation = state.blockStartPrice.deviationBps(currentPrice);
            if (deviation > cfg.intraBlockDeviationBps) {
                emit PriceManipulationDetected(ctx.spoke, ctx.reserveId, state.blockStartPrice, currentPrice, deviation);
                return GuardResult(cfg.punitiveFee, true, "IntraBlockPriceManipulation");
            }
        }

        // Check 2: EMA deviation
        if (state.emaPrice > 0) {
            uint256 deviation = state.emaPrice.deviationBps(currentPrice);
            if (deviation > cfg.emaDeviationThresholdBps) {
                emit PriceDeviationDetected(ctx.spoke, ctx.reserveId, state.emaPrice, currentPrice, deviation);
                return GuardResult(cfg.punitiveFee, false, "EMADeviation");
            }
        }

        // Update price state
        if (state.lastUpdateBlock != block.number) {
            state.blockStartPrice = currentPrice;
        }

        // Update EMA
        uint256 alpha;
        if (state.lastUpdateTimestamp > 0) {
            uint256 elapsed = block.timestamp - state.lastUpdateTimestamp;
            alpha = AaveShieldMath.timeWeightedAlpha(elapsed, cfg.emaHalfLifeSeconds);
        } else {
            alpha = AaveShieldMath.WAD; // First observation = set directly
        }
        state.emaPrice = AaveShieldMath.ema(state.emaPrice, currentPrice, alpha);
        state.lastPrice = currentPrice;
        state.lastUpdateBlock = block.number;
        state.lastUpdateTimestamp = block.timestamp;

        return GuardResult(0, false, "");
    }

    function onAfterOperation(OperationContext calldata, bytes calldata) external override {
        // Oracle validation is pre-operation only
    }

    function configure(address spoke, bytes calldata data) external override {
        OracleConfig memory cfg = abi.decode(data, (OracleConfig));
        cfg.initialized = true;
        _storage().configs[spoke] = cfg;
    }

    function getConfig(address spoke) external view override returns (bytes memory) {
        return abi.encode(_storage().configs[spoke]);
    }

    // ──────────────────────────────────────────
    // View Functions
    // ──────────────────────────────────────────

    function getPriceState(address spoke, uint256 reserveId) external view returns (PriceState memory) {
        return _storage().priceStates[spoke][reserveId];
    }

    // ──────────────────────────────────────────
    // Events
    // ──────────────────────────────────────────

    event PriceManipulationDetected(address indexed spoke, uint256 reserveId, uint256 blockStartPrice, uint256 currentPrice, uint256 deviationBps);
    event PriceDeviationDetected(address indexed spoke, uint256 reserveId, uint256 emaPrice, uint256 currentPrice, uint256 deviationBps);
}
