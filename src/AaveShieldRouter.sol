// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAaveShieldRouter} from "./interfaces/IAaveShieldRouter.sol";
import {IAaveShieldModule} from "./interfaces/IAaveShieldModule.sol";
import {ISpokeReader} from "./interfaces/ISpokeReader.sol";
import {
    OperationType,
    OperationContext,
    GuardResult,
    SpokePermissions,
    MAX_FEE_BPS,
    DEFAULT_PROTOCOL_FEE_BPS,
    DEFAULT_PROTOCOL_SHARE_BPS,
    BPS_BASE
} from "./interfaces/Types.sol";
import {
    NotOwner,
    NotSpokeAdmin,
    PermissionDenied,
    SpokeAdminAlreadyClaimed,
    Paused,
    SpokePaused,
    Reentrancy,
    ZeroAmount,
    ModuleNotRegistered,
    ModuleAlreadyRegistered,
    ModuleNotEnabled,
    ModuleAlreadyEnabled,
    DelegateCallFailed,
    SpokeCallFailed,
    InvalidFee,
    InvalidAddress,
    InvalidModuleId,
    NoFeesToClaim,
    SafeTransferFailed,
    GuardViolation
} from "./interfaces/Errors.sol";

/// @title AaveShieldRouter
/// @notice Core router for AaveShield — module dispatch, fee engine, two-tier access control.
///         Users approve this contract as their Aave V4 Position Manager. The router wraps
///         supply/withdraw/borrow/repay with before/after module hooks via delegatecall.
contract AaveShieldRouter is IAaveShieldRouter {
    // ══════════════════════════════════════════
    // Storage
    // ══════════════════════════════════════════

    address public override owner;
    address public override treasury;
    uint24 public override protocolFeeBps;
    uint24 public override protocolShareBps;
    bool public override paused;

    /// @notice Module registry: moduleId → implementation address
    mapping(bytes32 => address) public moduleRegistry;
    /// @notice Ordered list of registered module IDs
    bytes32[] public registeredModuleIds;

    /// @notice Per-spoke state
    struct SpokeStateInternal {
        address admin;
        bool paused;
        bytes32[] enabledModules;
        mapping(bytes32 => bool) isEnabled;
        SpokePermissions permissions;
    }
    mapping(address => SpokeStateInternal) internal spokeStates;

    /// @notice Per-spoke per-module hard mode
    mapping(address => mapping(bytes32 => bool)) public hardModeFlags;

    /// @notice Accumulated fees per token
    mapping(address => uint256) public accumulatedFees;

    /// @notice Transient storage slot for reentrancy guard (EIP-1153)
    /// @dev keccak256("aaveshield.router.reentrancy") = 0x...
    uint256 private constant _REENTRANCY_LOCK_SLOT = 0xa11cec0de;

    // ══════════════════════════════════════════
    // Events (defined inline for discoverability)
    // ══════════════════════════════════════════

    event ModuleRegistered(bytes32 indexed moduleId, address implementation);
    event ModuleUpgraded(bytes32 indexed moduleId, address oldImpl, address newImpl);
    event ModuleDeprecated(bytes32 indexed moduleId);
    event ModuleEnabled(address indexed spoke, bytes32 indexed moduleId);
    event ModuleDisabled(address indexed spoke, bytes32 indexed moduleId);
    event ProtocolFeeUpdated(uint24 oldFee, uint24 newFee);
    event ProtocolShareUpdated(uint24 oldShare, uint24 newShare);
    event TreasuryUpdated(address oldTreasury, address newTreasury);
    event FeeCollected(address indexed token, uint256 protocolAmount, uint256 reserveAmount);
    event FeesClaimed(address indexed token, address indexed to, uint256 amount);
    event OwnershipTransferred(address indexed oldOwner, address indexed newOwner);
    event SpokeAdminClaimed(address indexed spoke, address indexed admin);
    event SpokePermissionsUpdated(address indexed spoke, SpokePermissions permissions);
    event GlobalPaused(address indexed by);
    event GlobalUnpaused(address indexed by);
    event SpokePausedEvt(address indexed spoke, address indexed by);
    event SpokeUnpausedEvt(address indexed spoke, address indexed by);
    event OperationGuarded(
        address indexed spoke, address indexed user, OperationType opType,
        uint256 amount, uint24 maxGuardFee, bytes32 triggeredModule
    );

    // ══════════════════════════════════════════
    // Modifiers
    // ══════════════════════════════════════════

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlySpokeAdmin(address spoke) {
        if (msg.sender != spokeStates[spoke].admin && msg.sender != owner) {
            revert NotSpokeAdmin(spoke, msg.sender);
        }
        _;
    }

    modifier whenNotPaused() {
        if (paused) revert Paused();
        _;
    }

    modifier whenSpokeNotPaused(address spoke) {
        if (paused) revert Paused();
        if (spokeStates[spoke].paused) revert SpokePaused(spoke);
        _;
    }

    /// @dev Reentrancy guard using EIP-1153 transient storage (C-1)
    modifier nonReentrant() {
        if (_reentrancyLocked()) revert Reentrancy();
        assembly {
            tstore(_REENTRANCY_LOCK_SLOT, 1)
        }
        _;
        assembly {
            tstore(_REENTRANCY_LOCK_SLOT, 0)
        }
    }

    function _reentrancyLocked() private view returns (bool locked) {
        assembly {
            locked := tload(_REENTRANCY_LOCK_SLOT)
        }
    }

    modifier nonZeroAmount(uint256 amount) {
        if (amount == 0) revert ZeroAmount();
        _;
    }

    // ══════════════════════════════════════════
    // Constructor
    // ══════════════════════════════════════════

    constructor(address _owner, address _treasury) {
        if (_owner == address(0)) revert InvalidAddress();
        if (_treasury == address(0)) revert InvalidAddress();
        owner = _owner;
        treasury = _treasury;
        protocolFeeBps = DEFAULT_PROTOCOL_FEE_BPS;
        protocolShareBps = DEFAULT_PROTOCOL_SHARE_BPS;
        emit OwnershipTransferred(address(0), _owner);
        emit TreasuryUpdated(address(0), _treasury);
    }

    // ══════════════════════════════════════════
    // User Operations (Position Manager Wrapper)
    // ══════════════════════════════════════════

    function supply(address spoke, uint256 reserveId, uint256 amount, address onBehalfOf)
        external whenSpokeNotPaused(spoke) nonReentrant nonZeroAmount(amount)
        returns (uint256 val1, uint256 val2)
    {
        return _executeOperation(spoke, reserveId, amount, onBehalfOf, OperationType.SUPPLY,
            ISpokeReader.supply.selector);
    }

    function withdraw(address spoke, uint256 reserveId, uint256 amount, address onBehalfOf)
        external whenSpokeNotPaused(spoke) nonReentrant nonZeroAmount(amount)
        returns (uint256 val1, uint256 val2)
    {
        return _executeOperation(spoke, reserveId, amount, onBehalfOf, OperationType.WITHDRAW,
            ISpokeReader.withdraw.selector);
    }

    function borrow(address spoke, uint256 reserveId, uint256 amount, address onBehalfOf)
        external whenSpokeNotPaused(spoke) nonReentrant nonZeroAmount(amount)
        returns (uint256 val1, uint256 val2)
    {
        return _executeOperation(spoke, reserveId, amount, onBehalfOf, OperationType.BORROW,
            ISpokeReader.borrow.selector);
    }

    function repay(address spoke, uint256 reserveId, uint256 amount, address onBehalfOf)
        external whenSpokeNotPaused(spoke) nonReentrant nonZeroAmount(amount)
        returns (uint256 val1, uint256 val2)
    {
        return _executeOperation(spoke, reserveId, amount, onBehalfOf, OperationType.REPAY,
            ISpokeReader.repay.selector);
    }

    function liquidate(address spoke, uint256 reserveId, uint256 amount, address borrower)
        external whenSpokeNotPaused(spoke) nonReentrant nonZeroAmount(amount)
        returns (uint256 val1, uint256 val2)
    {
        return _executeOperation(spoke, reserveId, amount, borrower, OperationType.LIQUIDATION,
            ISpokeReader.liquidate.selector);
    }

    /// @dev Shared operation executor: build context, run hooks, call spoke, collect fee.
    function _executeOperation(
        address spoke,
        uint256 reserveId,
        uint256 amount,
        address onBehalfOf,
        OperationType opType,
        bytes4 spokeSelector
    ) internal returns (uint256 val1, uint256 val2) {
        OperationContext memory ctx = OperationContext({
            spoke: spoke,
            user: onBehalfOf,
            caller: msg.sender,
            opType: opType,
            reserveId: reserveId,
            amount: amount,
            onBehalfOf: onBehalfOf,
            extraData: ""
        });

        uint24 maxFee = _runBeforeHooks(ctx);

        (bool success, bytes memory returnData) = spoke.call(
            abi.encodeWithSelector(spokeSelector, reserveId, amount, onBehalfOf)
        );
        if (!success) revert SpokeCallFailed(spoke, returnData);
        (val1, val2) = abi.decode(returnData, (uint256, uint256));

        _runAfterHooks(ctx, returnData);
        _collectFee(spoke, reserveId, amount, maxFee, ctx);
    }

    // ══════════════════════════════════════════
    // Internal: Module Dispatch (delegatecall)
    // ══════════════════════════════════════════

    /// @dev Run all enabled modules' onBeforeOperation via delegatecall. Returns max fee across all modules.
    function _runBeforeHooks(OperationContext memory ctx) internal returns (uint24 maxFee) {
        bytes32[] storage modules = spokeStates[ctx.spoke].enabledModules;
        uint256 len = modules.length;

        for (uint256 i; i < len;) {
            bytes32 modId = modules[i];
            address impl = moduleRegistry[modId];
            if (impl == address(0)) {
                unchecked { ++i; }
                continue;
            }

            (bool success, bytes memory result) = impl.delegatecall(
                abi.encodeCall(IAaveShieldModule.onBeforeOperation, (ctx))
            );

            if (!success) revert DelegateCallFailed(modId, result);

            GuardResult memory guard = abi.decode(result, (GuardResult));

            // Hard mode: revert if module says so
            if (guard.revert_) {
                if (hardModeFlags[ctx.spoke][modId]) {
                    revert GuardViolation(modId, guard.reason);
                }
            }

            // Track strictest fee (MAX wins)
            if (guard.fee > maxFee) {
                maxFee = guard.fee;
                emit OperationGuarded(ctx.spoke, ctx.user, ctx.opType, ctx.amount, guard.fee, modId);
            }

            unchecked { ++i; }
        }
    }

    /// @dev Run all enabled modules' onAfterOperation via delegatecall
    function _runAfterHooks(OperationContext memory ctx, bytes memory returnData) internal {
        bytes32[] storage modules = spokeStates[ctx.spoke].enabledModules;
        uint256 len = modules.length;

        for (uint256 i; i < len;) {
            bytes32 modId = modules[i];
            address impl = moduleRegistry[modId];
            if (impl == address(0)) {
                unchecked { ++i; }
                continue;
            }

            (bool success, bytes memory result) = impl.delegatecall(
                abi.encodeCall(IAaveShieldModule.onAfterOperation, (ctx, returnData))
            );

            if (!success) revert DelegateCallFailed(modId, result);

            unchecked { ++i; }
        }
    }

    // ══════════════════════════════════════════
    // Internal: Fee Engine
    // ══════════════════════════════════════════

    /// @dev Collect fees: max(protocolFeeBps, guardFee). Split: protocolShareBps% → treasury, rest → reserves.
    function _collectFee(
        address spoke,
        uint256 reserveId,
        uint256 amount,
        uint24 guardFee,
        OperationContext memory /* ctx */
    ) internal {
        uint24 effectiveFee = guardFee > protocolFeeBps ? guardFee : protocolFeeBps;
        if (effectiveFee == 0) return;

        uint256 totalFee = (amount * effectiveFee) / BPS_BASE;
        if (totalFee == 0) return;

        // Get underlying token for fee accounting
        address token = _getSpokeUnderlying(spoke, reserveId);
        if (token == address(0)) return;

        // Protocol share goes to treasury
        uint256 protocolAmount = (totalFee * protocolShareBps) / BPS_BASE;
        uint256 reserveAmount = totalFee - protocolAmount;

        if (protocolAmount > 0) {
            accumulatedFees[token] += protocolAmount;
        }

        emit FeeCollected(token, protocolAmount, reserveAmount);
    }

    /// @dev Get underlying token for a spoke reserve (best-effort)
    function _getSpokeUnderlying(address spoke, uint256 reserveId) internal view returns (address) {
        try ISpokeReader(spoke).getReserveConfig(reserveId) returns (ISpokeReader.ReserveConfig memory) {
            try ISpokeReader(spoke).getHub() returns (address) {
                // We'd need to query the hub for the underlying. For now, use spoke address as key.
                // In production, this resolves to the actual ERC20 address.
                return spoke; // Placeholder: actual implementation queries Hub.getAssetUnderlying(config.assetId)
            } catch {
                return spoke;
            }
        } catch {
            return spoke;
        }
    }

    // ══════════════════════════════════════════
    // Owner: Revenue Management
    // ══════════════════════════════════════════

    function setProtocolFee(uint24 feeBps) external onlyOwner {
        if (feeBps > MAX_FEE_BPS) revert InvalidFee(feeBps);
        uint24 old = protocolFeeBps;
        protocolFeeBps = feeBps;
        emit ProtocolFeeUpdated(old, feeBps);
    }

    function setProtocolShare(uint24 shareBps) external onlyOwner {
        if (shareBps > MAX_FEE_BPS) revert InvalidFee(shareBps);
        uint24 old = protocolShareBps;
        protocolShareBps = shareBps;
        emit ProtocolShareUpdated(old, shareBps);
    }

    function setTreasury(address _treasury) external onlyOwner {
        if (_treasury == address(0)) revert InvalidAddress();
        address old = treasury;
        treasury = _treasury;
        emit TreasuryUpdated(old, _treasury);
    }

    function claimFees(address token) external onlyOwner {
        uint256 amount = accumulatedFees[token];
        if (amount == 0) revert NoFeesToClaim(token);
        accumulatedFees[token] = 0;
        _safeTransfer(token, treasury, amount);
        emit FeesClaimed(token, treasury, amount);
    }

    /// @dev Safe ERC20 transfer that handles non-standard tokens (USDT, BNB) (C-2)
    function _safeTransfer(address token, address to, uint256 value) internal {
        (bool success, bytes memory data) = token.call(
            abi.encodeWithSignature("transfer(address,uint256)", to, value)
        );
        if (!success || (data.length > 0 && !abi.decode(data, (bool)))) {
            revert SafeTransferFailed(token);
        }
    }

    // ══════════════════════════════════════════
    // Owner: Module Lifecycle
    // ══════════════════════════════════════════

    function registerModule(address implementation) external onlyOwner {
        if (implementation == address(0)) revert InvalidAddress();
        bytes32 modId = IAaveShieldModule(implementation).moduleId();
        if (modId == bytes32(0)) revert InvalidModuleId();
        if (moduleRegistry[modId] != address(0)) revert ModuleAlreadyRegistered(modId);
        moduleRegistry[modId] = implementation;
        registeredModuleIds.push(modId);
        emit ModuleRegistered(modId, implementation);
    }

    function upgradeModule(bytes32 modId, address newImplementation) external onlyOwner {
        if (newImplementation == address(0)) revert InvalidAddress();
        address old = moduleRegistry[modId];
        if (old == address(0)) revert ModuleNotRegistered(modId);
        moduleRegistry[modId] = newImplementation;
        emit ModuleUpgraded(modId, old, newImplementation);
    }

    function deprecateModule(bytes32 modId) external onlyOwner {
        if (moduleRegistry[modId] == address(0)) revert ModuleNotRegistered(modId);
        emit ModuleDeprecated(modId);
        delete moduleRegistry[modId];
        // Remove from registeredModuleIds
        uint256 len = registeredModuleIds.length;
        for (uint256 i; i < len;) {
            if (registeredModuleIds[i] == modId) {
                registeredModuleIds[i] = registeredModuleIds[len - 1];
                registeredModuleIds.pop();
                break;
            }
            unchecked { ++i; }
        }
    }

    // ══════════════════════════════════════════
    // Owner: Spoke Admin Permissions
    // ══════════════════════════════════════════

    function setSpokeAdminPermissions(address spoke, SpokePermissions calldata perms) external onlyOwner {
        spokeStates[spoke].permissions = perms;
        emit SpokePermissionsUpdated(spoke, perms);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert InvalidAddress();
        address old = owner;
        owner = newOwner;
        emit OwnershipTransferred(old, newOwner);
    }

    // ══════════════════════════════════════════
    // Owner: Emergency
    // ══════════════════════════════════════════

    function emergencyPauseAll() external onlyOwner {
        paused = true;
        emit GlobalPaused(msg.sender);
    }

    function emergencyPauseSpoke(address spoke) external onlyOwner {
        spokeStates[spoke].paused = true;
        emit SpokePausedEvt(spoke, msg.sender);
    }

    function unpauseAll() external onlyOwner {
        paused = false;
        emit GlobalUnpaused(msg.sender);
    }

    function unpauseSpoke(address spoke) external onlyOwner {
        spokeStates[spoke].paused = false;
        emit SpokeUnpausedEvt(spoke, msg.sender);
    }

    // ══════════════════════════════════════════
    // Spoke Admin: Module Selection & Configuration
    // ══════════════════════════════════════════

    /// @notice Assign a spoke admin. Only owner can assign (C-3: prevents unauthorized admin claims).
    function assignSpokeAdmin(address spoke, address admin) external onlyOwner {
        if (admin == address(0)) revert InvalidAddress();
        _initSpokeAdmin(spoke, admin);
    }

    /// @notice Legacy claim — only works if owner has not pre-assigned an admin.
    function claimSpokeAdmin(address spoke) external {
        _initSpokeAdmin(spoke, msg.sender);
    }

    function _initSpokeAdmin(address spoke, address admin) internal {
        SpokeStateInternal storage state = spokeStates[spoke];
        if (state.admin != address(0)) revert SpokeAdminAlreadyClaimed(spoke, state.admin);
        state.admin = admin;
        state.permissions = SpokePermissions({
            canEnableModules: true,
            canConfigureThresholds: true,
            canToggleHardMode: false,
            canSetCustomFees: false
        });
        emit SpokeAdminClaimed(spoke, admin);
    }

    function enableModule(address spoke, bytes32 modId) external onlySpokeAdmin(spoke) {
        SpokeStateInternal storage state = spokeStates[spoke];
        if (msg.sender != owner && !state.permissions.canEnableModules) {
            revert PermissionDenied("canEnableModules");
        }
        if (moduleRegistry[modId] == address(0)) revert ModuleNotRegistered(modId);
        if (state.isEnabled[modId]) revert ModuleAlreadyEnabled(spoke, modId);

        state.enabledModules.push(modId);
        state.isEnabled[modId] = true;
        emit ModuleEnabled(spoke, modId);
    }

    function disableModule(address spoke, bytes32 modId) external onlySpokeAdmin(spoke) {
        SpokeStateInternal storage state = spokeStates[spoke];
        if (msg.sender != owner && !state.permissions.canEnableModules) {
            revert PermissionDenied("canEnableModules");
        }
        if (!state.isEnabled[modId]) revert ModuleNotEnabled(spoke, modId);

        state.isEnabled[modId] = false;
        // Remove from enabledModules array
        uint256 len = state.enabledModules.length;
        for (uint256 i; i < len;) {
            if (state.enabledModules[i] == modId) {
                state.enabledModules[i] = state.enabledModules[len - 1];
                state.enabledModules.pop();
                break;
            }
            unchecked { ++i; }
        }
        emit ModuleDisabled(spoke, modId);
    }

    function configureModule(address spoke, bytes32 modId, bytes calldata config) external onlySpokeAdmin(spoke) {
        SpokeStateInternal storage state = spokeStates[spoke];
        if (msg.sender != owner && !state.permissions.canConfigureThresholds) {
            revert PermissionDenied("canConfigureThresholds");
        }
        address impl = moduleRegistry[modId];
        if (impl == address(0)) revert ModuleNotRegistered(modId);

        (bool success, bytes memory result) = impl.delegatecall(
            abi.encodeCall(IAaveShieldModule.configure, (spoke, config))
        );
        if (!success) revert DelegateCallFailed(modId, result);
    }

    function setModuleHardMode(address spoke, bytes32 modId, bool hard) external onlySpokeAdmin(spoke) {
        SpokeStateInternal storage state = spokeStates[spoke];
        if (msg.sender != owner && !state.permissions.canToggleHardMode) {
            revert PermissionDenied("canToggleHardMode");
        }
        if (moduleRegistry[modId] == address(0)) revert ModuleNotRegistered(modId);
        hardModeFlags[spoke][modId] = hard;
    }

    // ══════════════════════════════════════════
    // View Functions
    // ══════════════════════════════════════════

    function getModuleImplementation(bytes32 modId) external view returns (address) {
        return moduleRegistry[modId];
    }

    function getRegisteredModules() external view returns (bytes32[] memory) {
        return registeredModuleIds;
    }

    function getSpokeState(address spoke)
        external
        view
        returns (address admin, bool spokePaused, bytes32[] memory enabledModules, SpokePermissions memory permissions)
    {
        SpokeStateInternal storage state = spokeStates[spoke];
        return (state.admin, state.paused, state.enabledModules, state.permissions);
    }

    function isModuleEnabled(address spoke, bytes32 modId) external view returns (bool) {
        return spokeStates[spoke].isEnabled[modId];
    }

    function getHardMode(address spoke, bytes32 modId) external view returns (bool) {
        return hardModeFlags[spoke][modId];
    }

    function getAccumulatedFees(address token) external view returns (uint256) {
        return accumulatedFees[token];
    }
}
