// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../helpers/AaveShieldTestBase.sol";
import {OperationContext, GuardResult} from "../../src/interfaces/Types.sol";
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
    ModuleAlreadyEnabled,
    ModuleNotEnabled,
    InvalidFee,
    InvalidAddress,
    InvalidModuleId,
    NoFeesToClaim,
    SafeTransferFailed
} from "../../src/interfaces/Errors.sol";
import {SpokePermissions, DEFAULT_PROTOCOL_FEE_BPS, DEFAULT_PROTOCOL_SHARE_BPS} from "../../src/interfaces/Types.sol";

/// @title Dummy module for testing registration/dispatch
/// Uses ERC-7201 namespaced storage so config is accessible via delegatecall
contract DummyModule is IAaveShieldModule {
    bytes32 public constant DUMMY_ID = keccak256("DUMMY_MODULE");

    struct DummyStorage {
        uint24 guardFee;
        bool shouldRevert;
    }

    function _storage() private pure returns (DummyStorage storage s) {
        bytes32 slot = keccak256(abi.encode(uint256(keccak256("aaveshield.module.dummy")) - 1));
        assembly { s.slot := slot }
    }

    function setGuardFee(uint24 fee) external { _storage().guardFee = fee; }
    function setShouldRevert(bool r) external { _storage().shouldRevert = r; }

    function moduleId() external pure override returns (bytes32) { return DUMMY_ID; }
    function moduleName() external pure override returns (string memory) { return "Dummy"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }

    function onBeforeOperation(OperationContext calldata) external view override returns (GuardResult memory) {
        DummyStorage storage ds = _storage();
        return GuardResult(ds.guardFee, ds.shouldRevert, ds.shouldRevert ? "DummyRevert" : "");
    }

    function onAfterOperation(OperationContext calldata, bytes calldata) external override {}

    function configure(address, bytes calldata data) external override {
        (uint24 fee, bool rev) = abi.decode(data, (uint24, bool));
        _storage().guardFee = fee;
        _storage().shouldRevert = rev;
    }
    function getConfig(address) external view override returns (bytes memory) {
        DummyStorage storage ds = _storage();
        return abi.encode(ds.guardFee, ds.shouldRevert);
    }
}

contract AaveShieldRouterTest is AaveShieldTestBase {
    DummyModule public dummy;

    function setUp() public override {
        super.setUp();
        dummy = new DummyModule();
    }

    // ──────────────────────────────────────────
    // Constructor
    // ──────────────────────────────────────────

    function test_constructor_setsDefaults() public view {
        assertEq(router.owner(), owner);
        assertEq(router.treasury(), treasury);
        assertEq(router.protocolFeeBps(), DEFAULT_PROTOCOL_FEE_BPS);
        assertEq(router.protocolShareBps(), DEFAULT_PROTOCOL_SHARE_BPS);
        assertFalse(router.paused());
    }

    // ──────────────────────────────────────────
    // Module Registration
    // ──────────────────────────────────────────

    function test_registerModule_success() public {
        vm.prank(owner);
        router.registerModule(address(dummy));
        assertEq(router.getModuleImplementation(dummy.moduleId()), address(dummy));
    }

    function test_registerModule_notOwner_reverts() public {
        vm.prank(user1);
        vm.expectRevert(NotOwner.selector);
        router.registerModule(address(dummy));
    }

    function test_registerModule_duplicate_reverts() public {
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(ModuleAlreadyRegistered.selector, modId));
        router.registerModule(address(dummy));
    }

    function test_upgradeModule_success() public {
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));

        DummyModule dummy2 = new DummyModule();
        vm.prank(owner);
        router.upgradeModule(modId, address(dummy2));
        assertEq(router.getModuleImplementation(modId), address(dummy2));
    }

    function test_deprecateModule_success() public {
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));

        vm.prank(owner);
        router.deprecateModule(modId);
        assertEq(router.getModuleImplementation(modId), address(0));
    }

    // ──────────────────────────────────────────
    // Fee Management
    // ──────────────────────────────────────────

    function test_setProtocolFee_success() public {
        vm.prank(owner);
        router.setProtocolFee(100); // 1%
        assertEq(router.protocolFeeBps(), 100);
    }

    function test_setProtocolFee_tooHigh_reverts() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(InvalidFee.selector, 10001));
        router.setProtocolFee(10001);
    }

    function test_setProtocolShare_success() public {
        vm.prank(owner);
        router.setProtocolShare(8000); // 80%
        assertEq(router.protocolShareBps(), 8000);
    }

    function test_setTreasury_success() public {
        address newTreasury = address(0xBEEF);
        vm.prank(owner);
        router.setTreasury(newTreasury);
        assertEq(router.treasury(), newTreasury);
    }

    function test_setTreasury_zeroAddress_reverts() public {
        vm.prank(owner);
        vm.expectRevert(InvalidAddress.selector);
        router.setTreasury(address(0));
    }

    // ──────────────────────────────────────────
    // Spoke Admin
    // ──────────────────────────────────────────

    function test_claimSpokeAdmin_alreadyClaimed_reverts() public {
        // spokeAdmin already claimed in setUp
        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(
            SpokeAdminAlreadyClaimed.selector, address(spoke), spokeAdmin
        ));
        router.claimSpokeAdmin(address(spoke));
    }

    function test_spokeAdmin_enableDisableModule() public {
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));

        vm.prank(spokeAdmin);
        router.enableModule(address(spoke), modId);
        assertTrue(router.isModuleEnabled(address(spoke), modId));

        vm.prank(spokeAdmin);
        router.disableModule(address(spoke), modId);
        assertFalse(router.isModuleEnabled(address(spoke), modId));
    }

    function test_enableModule_withoutPermission_reverts() public {
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));

        // Revoke canEnableModules
        vm.prank(owner);
        router.setSpokeAdminPermissions(address(spoke), SpokePermissions({
            canEnableModules: false,
            canConfigureThresholds: true,
            canToggleHardMode: true,
            canSetCustomFees: true
        }));

        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(PermissionDenied.selector, "canEnableModules"));
        router.enableModule(address(spoke), modId);
    }

    function test_owner_canAlwaysEnableModule() public {
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));

        // Even with permissions revoked, owner can still enable
        vm.prank(owner);
        router.setSpokeAdminPermissions(address(spoke), SpokePermissions({
            canEnableModules: false,
            canConfigureThresholds: false,
            canToggleHardMode: false,
            canSetCustomFees: false
        }));

        vm.prank(owner);
        router.enableModule(address(spoke), modId);
        assertTrue(router.isModuleEnabled(address(spoke), modId));
    }

    // ──────────────────────────────────────────
    // Emergency Pause
    // ──────────────────────────────────────────

    function test_emergencyPauseAll() public {
        vm.prank(owner);
        router.emergencyPauseAll();
        assertTrue(router.paused());

        vm.prank(user1);
        vm.expectRevert(Paused.selector);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_emergencyPauseSpoke() public {
        vm.prank(owner);
        router.emergencyPauseSpoke(address(spoke));

        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(SpokePaused.selector, address(spoke)));
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_unpause() public {
        vm.prank(owner);
        router.emergencyPauseAll();

        vm.prank(owner);
        router.unpauseAll();
        assertFalse(router.paused());
    }

    // ──────────────────────────────────────────
    // Ownership
    // ──────────────────────────────────────────

    function test_transferOwnership() public {
        vm.prank(owner);
        router.transferOwnership(user1);
        assertEq(router.owner(), user1);
    }

    function test_transferOwnership_notOwner_reverts() public {
        vm.prank(user1);
        vm.expectRevert(NotOwner.selector);
        router.transferOwnership(user1);
    }

    // ──────────────────────────────────────────
    // Operation Dispatch
    // ──────────────────────────────────────────

    function test_supply_noModules_success() public {
        vm.prank(user1);
        (uint256 shares, uint256 supplied) = router.supply(address(spoke), 0, 1000e18, user1);
        assertEq(shares, 1000e18);
        assertEq(supplied, 1000e18);
    }

    function test_supply_withModule_feesCollected() public {
        registerAndEnableModule(dummy);

        // Configure via router (delegatecall writes to router's ERC-7201 storage)
        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(uint24(100), false)); // 1% fee

        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);

        // Fee should be accumulated
        // 1000e18 * 100 / 10000 = 10e18 total fee
        // 10e18 * 5000 / 10000 = 5e18 protocol share
        uint256 fees = router.getAccumulatedFees(address(spoke));
        assertEq(fees, 5e18);
    }

    function test_withdraw_success() public {
        vm.prank(user1);
        (uint256 shares, uint256 withdrawn) = router.withdraw(address(spoke), 0, 500e18, user1);
        assertEq(shares, 1000e18); // MockSpoke returns 1000e18
        assertEq(withdrawn, 1000e18);
    }

    function test_borrow_success() public {
        vm.prank(user1);
        (uint256 shares, uint256 borrowed) = router.borrow(address(spoke), 0, 800e18, user1);
        assertEq(shares, 1000e18);
        assertEq(borrowed, 1000e18);
    }

    function test_repay_success() public {
        vm.prank(user1);
        (uint256 shares, uint256 repaid) = router.repay(address(spoke), 0, 800e18, user1);
        assertEq(shares, 1000e18);
        assertEq(repaid, 1000e18);
    }

    // ──────────────────────────────────────────
    // Hard Mode Guard Violation
    // ──────────────────────────────────────────

    function test_hardMode_guardReverts() public {
        registerAndEnableModule(dummy);

        // Configure via router (delegatecall): shouldRevert = true
        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(uint24(200), true));

        // Enable hard mode
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        vm.prank(user1);
        vm.expectRevert(); // GuardViolation
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_softMode_guardDoesNotRevert() public {
        registerAndEnableModule(dummy);

        // Configure via router: shouldRevert=true, fee=200 (but hard mode OFF)
        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(uint24(200), true));

        // Hard mode OFF (default)
        vm.prank(user1);
        // Should NOT revert — soft mode just charges a fee
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    // ──────────────────────────────────────────
    // View Functions
    // ──────────────────────────────────────────

    function test_getSpokeState() public {
        (address admin, bool spokePaused, bytes32[] memory modules, SpokePermissions memory perms) =
            router.getSpokeState(address(spoke));
        assertEq(admin, spokeAdmin);
        assertFalse(spokePaused);
        assertEq(modules.length, 0);
        assertTrue(perms.canEnableModules);
    }

    function test_getRegisteredModules() public {
        vm.prank(owner);
        router.registerModule(address(dummy));

        bytes32[] memory modules = router.getRegisteredModules();
        assertEq(modules.length, 1);
        assertEq(modules[0], dummy.moduleId());
    }

    // ──────────────────────────────────────────
    // Security: Zero Amount (H-3)
    // ──────────────────────────────────────────

    function test_supply_zeroAmount_reverts() public {
        vm.prank(user1);
        vm.expectRevert(ZeroAmount.selector);
        router.supply(address(spoke), 0, 0, user1);
    }

    function test_withdraw_zeroAmount_reverts() public {
        vm.prank(user1);
        vm.expectRevert(ZeroAmount.selector);
        router.withdraw(address(spoke), 0, 0, user1);
    }

    function test_borrow_zeroAmount_reverts() public {
        vm.prank(user1);
        vm.expectRevert(ZeroAmount.selector);
        router.borrow(address(spoke), 0, 0, user1);
    }

    function test_repay_zeroAmount_reverts() public {
        vm.prank(user1);
        vm.expectRevert(ZeroAmount.selector);
        router.repay(address(spoke), 0, 0, user1);
    }

    // ──────────────────────────────────────────
    // Security: Module Validation (M-6, M-7)
    // ──────────────────────────────────────────

    function test_registerModule_zeroAddress_reverts() public {
        vm.prank(owner);
        vm.expectRevert(InvalidAddress.selector);
        router.registerModule(address(0));
    }

    function test_upgradeModule_zeroAddress_reverts() public {
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));

        vm.prank(owner);
        vm.expectRevert(InvalidAddress.selector);
        router.upgradeModule(modId, address(0));
    }

    // ──────────────────────────────────────────
    // Security: assignSpokeAdmin (C-3)
    // ──────────────────────────────────────────

    function test_assignSpokeAdmin_success() public {
        MockSpoke spoke2 = new MockSpoke();
        vm.prank(owner);
        router.assignSpokeAdmin(address(spoke2), user1);
        (address admin,,,) = router.getSpokeState(address(spoke2));
        assertEq(admin, user1);
    }

    function test_assignSpokeAdmin_notOwner_reverts() public {
        MockSpoke spoke2 = new MockSpoke();
        vm.prank(user1);
        vm.expectRevert(NotOwner.selector);
        router.assignSpokeAdmin(address(spoke2), user1);
    }

    function test_assignSpokeAdmin_zeroAddress_reverts() public {
        MockSpoke spoke2 = new MockSpoke();
        vm.prank(owner);
        vm.expectRevert(InvalidAddress.selector);
        router.assignSpokeAdmin(address(spoke2), address(0));
    }

    function test_assignSpokeAdmin_alreadyClaimed_reverts() public {
        // spoke already has admin from setUp
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(
            SpokeAdminAlreadyClaimed.selector, address(spoke), spokeAdmin
        ));
        router.assignSpokeAdmin(address(spoke), user1);
    }

    // ──────────────────────────────────────────
    // Security: Deprecate Module + Recheck
    // ──────────────────────────────────────────

    function test_deprecateModule_notRegistered_reverts() public {
        bytes32 fakeId = keccak256("FAKE");
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(ModuleNotRegistered.selector, fakeId));
        router.deprecateModule(fakeId);
    }

    function test_upgradeModule_notRegistered_reverts() public {
        bytes32 fakeId = keccak256("FAKE");
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(ModuleNotRegistered.selector, fakeId));
        router.upgradeModule(fakeId, address(dummy));
    }

    // ──────────────────────────────────────────
    // Misc View Coverage
    // ──────────────────────────────────────────

    function test_getHardMode_default() public view {
        bytes32 modId = dummy.moduleId();
        assertFalse(router.getHardMode(address(spoke), modId));
    }

    function test_getAccumulatedFees_default() public view {
        assertEq(router.getAccumulatedFees(address(0xBEEF)), 0);
    }

    function test_noFeesToClaim_reverts() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(NoFeesToClaim.selector, address(0xBEEF)));
        router.claimFees(address(0xBEEF));
    }

    function test_disableModule_notEnabled_reverts() public {
        bytes32 modId = dummy.moduleId();
        vm.prank(owner);
        router.registerModule(address(dummy));
        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(ModuleNotEnabled.selector, address(spoke), modId));
        router.disableModule(address(spoke), modId);
    }

    function test_enableModule_alreadyEnabled_reverts() public {
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(ModuleAlreadyEnabled.selector, address(spoke), modId));
        router.enableModule(address(spoke), modId);
    }

    function test_enableModule_notRegistered_reverts() public {
        bytes32 fakeId = keccak256("FAKE");
        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(ModuleNotRegistered.selector, fakeId));
        router.enableModule(address(spoke), fakeId);
    }

    function test_configureModule_notRegistered_reverts() public {
        bytes32 fakeId = keccak256("FAKE");
        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(ModuleNotRegistered.selector, fakeId));
        router.configureModule(address(spoke), fakeId, "");
    }

    function test_setModuleHardMode_notRegistered_reverts() public {
        bytes32 fakeId = keccak256("FAKE");
        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(ModuleNotRegistered.selector, fakeId));
        router.setModuleHardMode(address(spoke), fakeId, true);
    }

    function test_configureModule_permission_reverts() public {
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.setSpokeAdminPermissions(address(spoke), SpokePermissions({
            canEnableModules: true,
            canConfigureThresholds: false,
            canToggleHardMode: true,
            canSetCustomFees: true
        }));

        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(PermissionDenied.selector, "canConfigureThresholds"));
        router.configureModule(address(spoke), modId, abi.encode(uint24(100), false));
    }

    function test_setModuleHardMode_permission_reverts() public {
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();

        vm.prank(owner);
        router.setSpokeAdminPermissions(address(spoke), SpokePermissions({
            canEnableModules: true,
            canConfigureThresholds: true,
            canToggleHardMode: false,
            canSetCustomFees: true
        }));

        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(PermissionDenied.selector, "canToggleHardMode"));
        router.setModuleHardMode(address(spoke), modId, true);
    }

    function test_unpauseSpoke() public {
        vm.prank(owner);
        router.emergencyPauseSpoke(address(spoke));

        vm.prank(owner);
        router.unpauseSpoke(address(spoke));

        // Should be able to supply again
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_setProtocolShare_tooHigh_reverts() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(InvalidFee.selector, 10001));
        router.setProtocolShare(10001);
    }

    function test_transferOwnership_zeroAddress_reverts() public {
        vm.prank(owner);
        vm.expectRevert(InvalidAddress.selector);
        router.transferOwnership(address(0));
    }

    // ──────────────────────────────────────────
    // Deprecated Module Skip in Hooks
    // ──────────────────────────────────────────

    function test_deprecatedModule_skippedInBeforeHooks() public {
        registerAndEnableModule(dummy);

        // Configure the module via router
        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(uint24(0), false));

        // Now deprecate the module (sets impl to address(0))
        vm.prank(owner);
        router.deprecateModule(modId);

        // Operation should succeed — deprecated module skipped (impl == address(0))
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_deprecatedModule_skippedInAfterHooks() public {
        registerAndEnableModule(dummy);

        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(uint24(0), false));

        vm.prank(owner);
        router.deprecateModule(modId);

        // Withdraw also goes through after hooks — verify it passes
        vm.prank(user1);
        router.withdraw(address(spoke), 0, 500e18, user1);
    }

    // ──────────────────────────────────────────
    // Spoke Call Failure
    // ──────────────────────────────────────────

    function test_spokeCallFailed_reverts() public {
        spoke.setShouldRevert(true, "spoke down");

        vm.prank(user1);
        vm.expectRevert(); // SpokeCallFailed
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_spokeCallFailed_borrow() public {
        spoke.setShouldRevert(true, "borrow failed");

        vm.prank(user1);
        vm.expectRevert();
        router.borrow(address(spoke), 0, 500e18, user1);
    }

    function test_spokeCallFailed_withdraw() public {
        spoke.setShouldRevert(true, "withdraw failed");

        vm.prank(user1);
        vm.expectRevert();
        router.withdraw(address(spoke), 0, 500e18, user1);
    }

    function test_spokeCallFailed_repay() public {
        spoke.setShouldRevert(true, "repay failed");

        vm.prank(user1);
        vm.expectRevert();
        router.repay(address(spoke), 0, 500e18, user1);
    }

    function test_spokeCallFailed_liquidate() public {
        spoke.setShouldRevert(true, "liquidate failed");

        vm.prank(user1);
        vm.expectRevert();
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // claimFees + _safeTransfer
    // ──────────────────────────────────────────

    function test_claimFees_success() public {
        // Generate fees by doing a supply with a module that charges a guard fee
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(uint24(100), false)); // 1% fee

        vm.prank(user1);
        router.supply(address(spoke), 0, 10000e18, user1);

        // Fees accumulated for address(spoke) as token key
        // totalFee = 10000e18 * 100 / 10000 = 100e18
        // protocolAmount = 100e18 * 5000 / 10000 = 50e18
        uint256 fees = router.getAccumulatedFees(address(spoke));
        assertEq(fees, 50e18);

        // Give the router some tokens so transfer works
        spoke.mintTokens(address(router), 50e18);

        // Claim fees
        vm.prank(owner);
        router.claimFees(address(spoke));

        assertEq(router.getAccumulatedFees(address(spoke)), 0);
        assertEq(spoke.balanceOf(treasury), 50e18);
    }

    function test_claimFees_transferFailed_reverts() public {
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(uint24(100), false));

        vm.prank(user1);
        router.supply(address(spoke), 0, 10000e18, user1);

        // Make transfer fail (no tokens minted to router)
        spoke.setTransferShouldFail(true);

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(SafeTransferFailed.selector, address(spoke)));
        router.claimFees(address(spoke));
    }

    // ──────────────────────────────────────────
    // Global Pause on All Operations
    // ──────────────────────────────────────────

    function test_globalPause_blocksWithdraw() public {
        vm.prank(owner);
        router.emergencyPauseAll();

        vm.prank(user1);
        vm.expectRevert(Paused.selector);
        router.withdraw(address(spoke), 0, 500e18, user1);
    }

    function test_globalPause_blocksBorrow() public {
        vm.prank(owner);
        router.emergencyPauseAll();

        vm.prank(user1);
        vm.expectRevert(Paused.selector);
        router.borrow(address(spoke), 0, 500e18, user1);
    }

    function test_globalPause_blocksRepay() public {
        vm.prank(owner);
        router.emergencyPauseAll();

        vm.prank(user1);
        vm.expectRevert(Paused.selector);
        router.repay(address(spoke), 0, 500e18, user1);
    }

    function test_globalPause_blocksLiquidate() public {
        vm.prank(owner);
        router.emergencyPauseAll();

        vm.prank(user1);
        vm.expectRevert(Paused.selector);
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // Spoke Pause on All Operations
    // ──────────────────────────────────────────

    function test_spokePause_blocksWithdraw() public {
        vm.prank(owner);
        router.emergencyPauseSpoke(address(spoke));

        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(SpokePaused.selector, address(spoke)));
        router.withdraw(address(spoke), 0, 500e18, user1);
    }

    function test_spokePause_blocksBorrow() public {
        vm.prank(owner);
        router.emergencyPauseSpoke(address(spoke));

        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(SpokePaused.selector, address(spoke)));
        router.borrow(address(spoke), 0, 500e18, user1);
    }

    function test_spokePause_blocksLiquidate() public {
        vm.prank(owner);
        router.emergencyPauseSpoke(address(spoke));

        vm.prank(user1);
        vm.expectRevert(abi.encodeWithSelector(SpokePaused.selector, address(spoke)));
        router.liquidate(address(spoke), 0, 500e18, user2);
    }

    // ──────────────────────────────────────────
    // disableModule Permission Denied
    // ──────────────────────────────────────────

    function test_disableModule_withoutPermission_reverts() public {
        registerAndEnableModule(dummy);

        vm.prank(owner);
        router.setSpokeAdminPermissions(address(spoke), SpokePermissions({
            canEnableModules: false,
            canConfigureThresholds: true,
            canToggleHardMode: true,
            canSetCustomFees: true
        }));

        bytes32 modId = dummy.moduleId();
        vm.prank(spokeAdmin);
        vm.expectRevert(abi.encodeWithSelector(PermissionDenied.selector, "canEnableModules"));
        router.disableModule(address(spoke), modId);
    }

    // ──────────────────────────────────────────
    // Multi-element Array Loops (deprecate/disable with >1 modules)
    // ──────────────────────────────────────────

    function test_deprecateModule_multiElement_loop() public {
        DummyModule2 dummy2 = new DummyModule2();
        DummyModule3 dummy3 = new DummyModule3();

        // Cache module IDs before pranking (external calls consume pranks)
        bytes32 modId1 = dummy.moduleId();
        bytes32 modId2 = dummy2.moduleId();
        bytes32 modId3 = dummy3.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));
        vm.prank(owner);
        router.registerModule(address(dummy2));
        vm.prank(owner);
        router.registerModule(address(dummy3));

        // Deprecate the first module (requires loop iteration)
        vm.prank(owner);
        router.deprecateModule(modId1);
        assertEq(router.getModuleImplementation(modId1), address(0));

        // Remaining modules still work
        assertEq(router.getModuleImplementation(modId2), address(dummy2));
        assertEq(router.getModuleImplementation(modId3), address(dummy3));

        // Deprecate a middle module
        vm.prank(owner);
        router.deprecateModule(modId2);
        bytes32[] memory remaining = router.getRegisteredModules();
        assertEq(remaining.length, 1);
        assertEq(remaining[0], modId3);
    }

    function test_disableModule_multiElement_loop() public {
        DummyModule2 dummy2 = new DummyModule2();
        DummyModule3 dummy3 = new DummyModule3();

        bytes32 modId1 = dummy.moduleId();
        bytes32 modId2 = dummy2.moduleId();
        bytes32 modId3 = dummy3.moduleId();

        vm.prank(owner);
        router.registerModule(address(dummy));
        vm.prank(owner);
        router.registerModule(address(dummy2));
        vm.prank(owner);
        router.registerModule(address(dummy3));

        // Enable all three
        vm.prank(spokeAdmin);
        router.enableModule(address(spoke), modId1);
        vm.prank(spokeAdmin);
        router.enableModule(address(spoke), modId2);
        vm.prank(spokeAdmin);
        router.enableModule(address(spoke), modId3);

        // Disable first (requires loop to find and remove)
        vm.prank(spokeAdmin);
        router.disableModule(address(spoke), modId1);
        assertFalse(router.isModuleEnabled(address(spoke), modId1));
        assertTrue(router.isModuleEnabled(address(spoke), modId2));
        assertTrue(router.isModuleEnabled(address(spoke), modId3));

        // Disable middle
        vm.prank(spokeAdmin);
        router.disableModule(address(spoke), modId2);
        assertFalse(router.isModuleEnabled(address(spoke), modId2));
    }

    // ──────────────────────────────────────────
    // Zero Amount on Liquidate
    // ──────────────────────────────────────────

    function test_liquidate_zeroAmount_reverts() public {
        vm.prank(user1);
        vm.expectRevert(ZeroAmount.selector);
        router.liquidate(address(spoke), 0, 0, user2);
    }

    // ──────────────────────────────────────────
    // Liquidate Success
    // ──────────────────────────────────────────

    function test_liquidate_success() public {
        vm.prank(user1);
        (uint256 collateral, uint256 debt) = router.liquidate(address(spoke), 0, 500e18, user2);
        assertEq(collateral, 1000e18);
        assertEq(debt, 1000e18);
    }

    // ──────────────────────────────────────────
    // Constructor Edge Cases
    // ──────────────────────────────────────────

    function test_constructor_zeroOwner_reverts() public {
        vm.expectRevert(InvalidAddress.selector);
        new AaveShieldRouter(address(0), treasury);
    }

    function test_constructor_zeroTreasury_reverts() public {
        vm.expectRevert(InvalidAddress.selector);
        new AaveShieldRouter(owner, address(0));
    }

    // ──────────────────────────────────────────
    // Not Spoke Admin
    // ──────────────────────────────────────────

    function test_randomUser_cannotEnableModule() public {
        bytes32 modId = dummy.moduleId();
        vm.prank(owner);
        router.registerModule(address(dummy));

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(NotSpokeAdmin.selector, address(spoke), attacker));
        router.enableModule(address(spoke), modId);
    }

    function test_randomUser_cannotDisableModule() public {
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(NotSpokeAdmin.selector, address(spoke), attacker));
        router.disableModule(address(spoke), modId);
    }

    function test_randomUser_cannotConfigureModule() public {
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(NotSpokeAdmin.selector, address(spoke), attacker));
        router.configureModule(address(spoke), modId, abi.encode(uint24(100), false));
    }

    function test_randomUser_cannotSetHardMode() public {
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(NotSpokeAdmin.selector, address(spoke), attacker));
        router.setModuleHardMode(address(spoke), modId, true);
    }

    // ──────────────────────────────────────────
    // Fee Engine Edge Cases
    // ──────────────────────────────────────────

    function test_zeroProtocolFee_noAccumulation() public {
        vm.prank(owner);
        router.setProtocolFee(0);

        vm.prank(user1);
        router.supply(address(spoke), 0, 10000e18, user1);

        assertEq(router.getAccumulatedFees(address(spoke)), 0);
    }

    function test_guardFeeHigherThanProtocol_usesGuardFee() public {
        registerAndEnableModule(dummy);
        bytes32 modId = dummy.moduleId();

        // Set guard fee = 500 BPS (5%), protocol fee = 5 BPS (0.05%)
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(uint24(500), false));

        vm.prank(user1);
        router.supply(address(spoke), 0, 10000e18, user1);

        // totalFee = 10000e18 * 500 / 10000 = 500e18
        // protocolAmount = 500e18 * 5000 / 10000 = 250e18
        uint256 fees = router.getAccumulatedFees(address(spoke));
        assertEq(fees, 250e18);
    }
}

/// @dev Additional dummy modules with unique IDs for multi-module array tests
contract DummyModule2 is IAaveShieldModule {
    bytes32 public constant DUMMY_ID2 = keccak256("DUMMY_MODULE_2");
    function moduleId() external pure override returns (bytes32) { return DUMMY_ID2; }
    function moduleName() external pure override returns (string memory) { return "Dummy2"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }
    function onBeforeOperation(OperationContext calldata) external pure override returns (GuardResult memory) {
        return GuardResult(0, false, "");
    }
    function onAfterOperation(OperationContext calldata, bytes calldata) external override {}
    function configure(address, bytes calldata) external override {}
    function getConfig(address) external pure override returns (bytes memory) { return ""; }
}

contract DummyModule3 is IAaveShieldModule {
    bytes32 public constant DUMMY_ID3 = keccak256("DUMMY_MODULE_3");
    function moduleId() external pure override returns (bytes32) { return DUMMY_ID3; }
    function moduleName() external pure override returns (string memory) { return "Dummy3"; }
    function moduleVersion() external pure override returns (string memory) { return "1.0.0"; }
    function onBeforeOperation(OperationContext calldata) external pure override returns (GuardResult memory) {
        return GuardResult(0, false, "");
    }
    function onAfterOperation(OperationContext calldata, bytes calldata) external override {}
    function configure(address, bytes calldata) external override {}
    function getConfig(address) external pure override returns (bytes memory) { return ""; }
}
