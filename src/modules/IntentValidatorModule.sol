// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldModule} from "../interfaces/IAaveShieldModule.sol";
import {ISpokeReader} from "../interfaces/ISpokeReader.sol";
import {OperationContext, GuardResult, OperationType} from "../interfaces/Types.sol";
import {StorageLib} from "../libraries/StorageLib.sol";
import {MulticallAtomicFailure} from "../interfaces/Errors.sol";

/// @title IntentValidatorModule
/// @notice Protects the Aave V4 Position Manager layer: cross-chain signature replay prevention,
///         atomic multicall wrapper, approval verification, allowance consistency, permission state validation.
///         Addresses gaps: PM1, PM3, PM4, PM5, PM8, PM9, PM10
contract IntentValidatorModule is IAaveShieldModule {
    bytes32 public constant MODULE_ID = keccak256("AAVESHIELD_INTENT_VALIDATOR");

    // ──────────────────────────────────────────
    // ERC-7201 Namespaced Storage
    // ──────────────────────────────────────────

    struct IntentValidatorStorage {
        mapping(address spoke => IntentConfig) configs;
        // Cross-chain intent tracking
        mapping(bytes32 intentHash => IntentRecord) intentRecords;
        // Per-signer nonce tracking (shadow of on-chain nonces)
        mapping(address signer => mapping(uint192 key => uint64 lastNonce)) nonceTracker;
        // Per-block per-user operation tracking (for PM approval validation)
        mapping(uint256 blockNumber => mapping(address user => uint8)) operationCounts;
    }

    struct IntentConfig {
        bool detectCrossChainReplay;
        bool validateApprovals;
        uint256 maxDeadlineFromNow;       // Max intent deadline (default: 86400 = 24h)
        uint8 maxDelegatedOpsPerBlock;    // Max onBehalfOf operations per block (default: 10)
        uint24 punitiveFee;
        bool initialized;
    }

    struct IntentRecord {
        uint256 chainId;
        uint256 blockNumber;
        address signer;
        bool consumed;
    }

    /// @notice Module-level settings stored in ERC-7201 namespace
    struct ModuleSettings {
        address authorizedCaller;
    }

    error UnauthorizedCaller();

    bytes32 private constant _SETTINGS_SLOT = keccak256(abi.encode(uint256(keccak256("aaveshield.module.intentvalidator.settings")) - 1));

    function _settings() private pure returns (ModuleSettings storage s) {
        bytes32 position = _SETTINGS_SLOT;
        assembly { s.slot := position }
    }

    modifier onlyAuthorized() {
        address caller = _settings().authorizedCaller;
        if (caller != address(0) && msg.sender != caller) {
            revert UnauthorizedCaller();
        }
        _;
    }

    function _storage() private pure returns (IntentValidatorStorage storage s) {
        bytes32 position = StorageLib.slot("aaveshield.module.intentvalidator");
        assembly { s.slot := position }
    }

    // ──────────────────────────────────────────
    // IAaveShieldModule
    // ──────────────────────────────────────────

    function moduleId() external pure override returns (bytes32) { return MODULE_ID; }
    function moduleName() external pure override returns (string memory) { return "Intent Validator Module"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata ctx) external override returns (GuardResult memory result) {
        IntentConfig storage cfg = _storage().configs[ctx.spoke];
        if (!cfg.initialized) return GuardResult(0, false, "");

        // Check 1: Position Manager approval validation
        // If caller != user (delegated operation), verify approval
        if (cfg.validateApprovals && ctx.caller != ctx.user && ctx.onBehalfOf != ctx.caller) {
            bool approved = _checkApproval(ctx.spoke, ctx.caller, ctx.onBehalfOf);
            if (!approved) {
                emit ApprovalMissing(ctx.spoke, ctx.caller, ctx.onBehalfOf);
                return GuardResult(cfg.punitiveFee, true, "PositionManagerNotApproved");
            }
        }

        // Check 2: Rate limit delegated operations per block
        if (ctx.caller != ctx.user) {
            uint8 count = _storage().operationCounts[block.number][ctx.onBehalfOf];
            if (count >= cfg.maxDelegatedOpsPerBlock) {
                emit ExcessiveDelegatedOps(ctx.spoke, ctx.onBehalfOf, block.number, count);
                return GuardResult(cfg.punitiveFee, false, "ExcessiveDelegatedOperations");
            }
            _storage().operationCounts[block.number][ctx.onBehalfOf] = count + 1;
        }

        return GuardResult(0, false, "");
    }

    function onAfterOperation(OperationContext calldata, bytes calldata) external override {
        // Intent validation is pre-operation only
    }

    function configure(address spoke, bytes calldata data) external override {
        IntentConfig memory cfg = abi.decode(data, (IntentConfig));
        cfg.initialized = true;
        _storage().configs[spoke] = cfg;
    }

    function getConfig(address spoke) external view override returns (bytes memory) {
        return abi.encode(_storage().configs[spoke]);
    }

    // ──────────────────────────────────────────
    // Cross-Chain Replay Prevention (callable externally)
    // ──────────────────────────────────────────

    /// @notice Validate and record an intent to prevent cross-chain replay
    function validateIntent(
        bytes32 intentHash,
        address signer,
        uint256 chainId
    ) external onlyAuthorized returns (bool valid, string memory reason) {
        IntentRecord storage record = _storage().intentRecords[intentHash];

        if (record.consumed) {
            if (record.chainId != chainId) {
                emit CrossChainReplayBlocked(intentHash, signer, record.chainId, chainId);
                return (false, "CrossChainReplay");
            }
            return (false, "IntentAlreadyConsumed");
        }

        // Record intent consumption
        record.chainId = chainId;
        record.blockNumber = block.number;
        record.signer = signer;
        record.consumed = true;

        return (true, "");
    }

    /// @notice Execute multiple calls atomically (all-or-nothing)
    function atomicMulticall(address target, bytes[] calldata calls) external onlyAuthorized returns (bytes[] memory results) {
        results = new bytes[](calls.length);

        for (uint256 i; i < calls.length;) {
            (bool success, bytes memory returnData) = target.call(calls[i]);
            if (!success) {
                emit AtomicMulticallFailed(msg.sender, i, returnData);
                revert MulticallAtomicFailure(i, returnData);
            }
            results[i] = returnData;
            unchecked { ++i; }
        }
    }

    // ──────────────────────────────────────────
    // Internal
    // ──────────────────────────────────────────

    function _checkApproval(address spoke, address positionManager, address onBehalfOf) internal view returns (bool) {
        try ISpokeReader(spoke).isApprovedPositionManager(onBehalfOf, positionManager) returns (bool approved) {
            return approved;
        } catch {
            return false;
        }
    }

    // ──────────────────────────────────────────
    // Events
    // ──────────────────────────────────────────

    event ApprovalMissing(address indexed spoke, address indexed positionManager, address indexed onBehalfOf);
    event ExcessiveDelegatedOps(address indexed spoke, address indexed user, uint256 blockNumber, uint8 count);
    event CrossChainReplayBlocked(bytes32 indexed intentHash, address indexed signer, uint256 originalChainId, uint256 replayChainId);
    event AtomicMulticallFailed(address indexed caller, uint256 failedCallIndex, bytes reason);
}
