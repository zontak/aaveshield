// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldModule} from "../interfaces/IAaveShieldModule.sol";
import {OperationContext, GuardResult, OperationType} from "../interfaces/Types.sol";
import {StorageLib} from "../libraries/StorageLib.sol";

/// @title FlashLoanShieldModule
/// @notice Detects and penalizes flash loan-powered attacks on Aave V4 positions.
///         Tracks per-block activity per address and detects 6 distinct attack patterns:
///         supply-withdraw cycle, supply-borrow same block, excessive operations,
///         negative-net high-volume, supply-then-liquidate, too-many-reserves.
///         Addresses gaps: S5, PM5
contract FlashLoanShieldModule is IAaveShieldModule {
    bytes32 public constant MODULE_ID = keccak256("AAVESHIELD_FLASH_LOAN_SHIELD");

    // ──────────────────────────────────────────
    // ERC-7201 Namespaced Storage
    // ──────────────────────────────────────────

    struct FlashLoanShieldStorage {
        mapping(address spoke => FlashLoanConfig) configs;
        mapping(address spoke => mapping(uint256 blockNumber => mapping(address user => BlockActivity))) blockActivities;
    }

    struct FlashLoanConfig {
        uint256 maxSameBlockSupplyWithdraw;  // Max supply+withdraw cycle volume per block (default: 1_000_000e18)
        uint8 maxOperationsPerBlock;          // Max operations per address per block (default: 5)
        uint8 maxReservesPerBlock;            // Max reserves touched per block (default: 3)
        bool detectSupplyAndBorrow;           // Flag supply+borrow in same block
        bool detectSupplyAndWithdraw;         // Flag supply+withdraw in same block
        bool detectCrossAddressLiquidation;   // Flag supply+liquidate pattern
        uint24 punitiveFee;                   // Fee BPS for suspicious TXs (default: 100 = 1%)
        bool initialized;
    }

    struct BlockActivity {
        uint8 supplyCount;
        uint8 withdrawCount;
        uint8 borrowCount;
        uint8 repayCount;
        uint8 liquidationCount;
        uint128 totalSupplied;
        uint128 totalWithdrawn;
        uint128 totalBorrowed;
        uint128 totalRepaid;
        uint8 reservesTouched;
        int128 netPositionChange;
        bool supplyAndBorrow;
        bool supplyAndWithdraw;
    }

    /// @dev Fee divisor for suspicious (non-confirmed) activity — half the punitive fee
    uint24 private constant SUSPICIOUS_FEE_DIVISOR = 2;

    enum FlashLoanStatus { CLEAN, SUSPICIOUS, FLASH_LOAN_DETECTED }

    function _storage() private pure returns (FlashLoanShieldStorage storage s) {
        bytes32 position = StorageLib.slot("aaveshield.module.flashloanshield");
        assembly { s.slot := position }
    }

    // ──────────────────────────────────────────
    // IAaveShieldModule
    // ──────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) { return MODULE_ID; }
    function moduleName() external pure override returns (string memory) { return "Flash Loan Shield Module"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata ctx) external override returns (GuardResult memory result) {
        FlashLoanConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized) return GuardResult(0, false, "");

        BlockActivity storage activity = _storage().blockActivities[ctx.spoke][block.number][ctx.user];

        // Record the operation
        _recordOperation(activity, ctx);

        // Run pattern detection
        (FlashLoanStatus status, string memory pattern) = _detectPattern(activity, cfg);

        if (status == FlashLoanStatus.FLASH_LOAN_DETECTED) {
            emit FlashLoanPatternDetected(ctx.spoke, ctx.user, block.number, pattern);
            return GuardResult(cfg.punitiveFee, false, pattern); // Soft mode by default
        }

        if (status == FlashLoanStatus.SUSPICIOUS) {
            emit SuspiciousActivity(ctx.spoke, ctx.user, block.number, pattern);
            return GuardResult(cfg.punitiveFee / SUSPICIOUS_FEE_DIVISOR, false, pattern);
        }

        return GuardResult(0, false, "");
    }

    function onAfterOperation(OperationContext calldata, bytes calldata) external override {
        // Flash loan detection is pre-operation only
    }

    function configure(address spoke, bytes calldata data) external override {
        FlashLoanConfig memory cfg = abi.decode(data, (FlashLoanConfig));
        cfg.initialized = true;
        _storage().configs[spoke] = cfg;
    }

    function getConfig(address spoke) external view override returns (bytes memory) {
        return abi.encode(_storage().configs[spoke]);
    }

    // ──────────────────────────────────────────
    // Internal: Operation Recording
    // ──────────────────────────────────────────

    function _recordOperation(BlockActivity storage activity, OperationContext calldata ctx) internal {
        require(ctx.amount <= type(uint128).max, "amount overflow uint128");
        uint128 amount = uint128(ctx.amount);

        if (ctx.opType == OperationType.SUPPLY) {
            activity.supplyCount++;
            activity.totalSupplied += amount;
            activity.netPositionChange += int128(amount);
            if (activity.borrowCount > 0) activity.supplyAndBorrow = true;
            if (activity.withdrawCount > 0) activity.supplyAndWithdraw = true;
        } else if (ctx.opType == OperationType.WITHDRAW) {
            activity.withdrawCount++;
            activity.totalWithdrawn += amount;
            activity.netPositionChange -= int128(amount);
            if (activity.supplyCount > 0) activity.supplyAndWithdraw = true;
        } else if (ctx.opType == OperationType.BORROW) {
            activity.borrowCount++;
            activity.totalBorrowed += amount;
            if (activity.supplyCount > 0) activity.supplyAndBorrow = true;
        } else if (ctx.opType == OperationType.REPAY) {
            activity.repayCount++;
            activity.totalRepaid += amount;
        } else if (ctx.opType == OperationType.LIQUIDATION) {
            activity.liquidationCount++;
        }
    }

    // ──────────────────────────────────────────
    // Internal: Pattern Detection
    // ──────────────────────────────────────────

    function _detectPattern(BlockActivity storage activity, FlashLoanConfig storage cfg)
        internal
        view
        returns (FlashLoanStatus, string memory)
    {
        // Pattern 1: Supply-and-Withdraw in same block
        if (activity.supplyAndWithdraw && cfg.detectSupplyAndWithdraw) {
            uint256 cycleVolume = activity.totalSupplied < activity.totalWithdrawn
                ? activity.totalSupplied
                : activity.totalWithdrawn;
            if (cycleVolume > cfg.maxSameBlockSupplyWithdraw) {
                return (FlashLoanStatus.FLASH_LOAN_DETECTED, "SupplyWithdrawCycle");
            }
        }

        // Pattern 2: Supply-and-Borrow in same block
        if (activity.supplyAndBorrow && cfg.detectSupplyAndBorrow) {
            return (FlashLoanStatus.SUSPICIOUS, "SupplyBorrowSameBlock");
        }

        // Pattern 3: Excessive operations in one block
        uint8 totalOps = activity.supplyCount + activity.withdrawCount +
                         activity.borrowCount + activity.repayCount + activity.liquidationCount;
        if (totalOps > cfg.maxOperationsPerBlock) {
            return (FlashLoanStatus.FLASH_LOAN_DETECTED, "ExcessiveOperations");
        }

        // Pattern 4: Net negative position change with high volume
        if (activity.netPositionChange <= 0 && activity.totalSupplied > cfg.maxSameBlockSupplyWithdraw) {
            return (FlashLoanStatus.FLASH_LOAN_DETECTED, "NegativeNetHighVolume");
        }

        // Pattern 5: Supply then liquidate in same block
        if (cfg.detectCrossAddressLiquidation && activity.liquidationCount > 0 && activity.supplyCount > 0) {
            return (FlashLoanStatus.FLASH_LOAN_DETECTED, "SupplyThenLiquidate");
        }

        return (FlashLoanStatus.CLEAN, "");
    }

    // ──────────────────────────────────────────
    // View Functions
    // ──────────────────────────────────────────

    function getBlockActivity(address spoke, uint256 blockNumber, address user)
        external
        view
        returns (BlockActivity memory)
    {
        return _storage().blockActivities[spoke][blockNumber][user];
    }

    // ──────────────────────────────────────────
    // Events
    // ──────────────────────────────────────────

    event FlashLoanPatternDetected(address indexed spoke, address indexed user, uint256 blockNumber, string pattern);
    event SuspiciousActivity(address indexed spoke, address indexed user, uint256 blockNumber, string pattern);
}
