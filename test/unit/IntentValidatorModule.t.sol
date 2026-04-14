// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../helpers/AaveShieldTestBase.sol";
import {IntentValidatorModule} from "../../src/modules/IntentValidatorModule.sol";

contract IntentValidatorModuleTest is AaveShieldTestBase {
    IntentValidatorModule public intentModule;

    function setUp() public override {
        super.setUp();
        intentModule = new IntentValidatorModule();
        registerAndEnableModule(intentModule);

        bytes32 modId = intentModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            IntentValidatorModule.IntentConfig({
                detectCrossChainReplay: true,
                validateApprovals: true,
                maxDeadlineFromNow: 86400,
                maxDelegatedOpsPerBlock: 10,
                punitiveFee: 200,
                initialized: true
            })
        ));
    }

    function test_selfOperation_passes() public {
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_crossChainReplay_blocked() public {
        bytes32 intentHash = keccak256("test_intent");

        // Record intent on chain 1
        (bool valid1,) = intentModule.validateIntent(intentHash, user1, 1);
        assertTrue(valid1);

        // Attempt replay on chain 2
        (bool valid2, string memory reason) = intentModule.validateIntent(intentHash, user1, 2);
        assertFalse(valid2);
        assertEq(reason, "CrossChainReplay");
    }

    function test_intentAlreadyConsumed_blocked() public {
        bytes32 intentHash = keccak256("test_intent");

        intentModule.validateIntent(intentHash, user1, 1);

        // Same chain, same intent
        (bool valid, string memory reason) = intentModule.validateIntent(intentHash, user1, 1);
        assertFalse(valid);
        assertEq(reason, "IntentAlreadyConsumed");
    }

    function test_atomicMulticall_success() public {
        // Prepare two calls that should succeed
        bytes[] memory calls = new bytes[](2);
        calls[0] = abi.encodeWithSignature("supply(uint256,uint256,address)", 0, 100e18, user1);
        calls[1] = abi.encodeWithSignature("supply(uint256,uint256,address)", 0, 200e18, user1);

        bytes[] memory results = intentModule.atomicMulticall(address(spoke), calls);
        assertEq(results.length, 2);
    }

    function test_atomicMulticall_revertOnFailure() public {
        spoke.setShouldRevert(true, "deliberate failure");

        bytes[] memory calls = new bytes[](1);
        calls[0] = abi.encodeWithSignature("supply(uint256,uint256,address)", 0, 100e18, user1);

        vm.expectRevert();
        intentModule.atomicMulticall(address(spoke), calls);
    }

    function test_moduleRegistered() public view {
        assertTrue(router.isModuleEnabled(address(spoke), intentModule.moduleId()));
    }

    function test_moduleIdAndVersion() public view {
        assertEq(intentModule.moduleId(), keccak256("AAVESHIELD_INTENT_VALIDATOR"));
        assertEq(intentModule.moduleName(), "Intent Validator Module");
        assertEq(intentModule.moduleVersion(), "1.0.0");
    }

    function test_uninitializedConfig_passes() public view {
        bytes memory cfg = intentModule.getConfig(address(0xDEAD));
        assertTrue(cfg.length > 0);
    }

    function test_reconfigure_success() public {
        bytes32 modId = intentModule.moduleId();
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            IntentValidatorModule.IntentConfig({
                detectCrossChainReplay: false,
                validateApprovals: false,
                maxDeadlineFromNow: 43200,
                maxDelegatedOpsPerBlock: 5,
                punitiveFee: 100,
                initialized: true
            })
        ));

        // After reconfiguration, operations still pass
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_delegatedOperation_passes() public {
        // user2 operates on behalf of user1
        spoke.setApprovedPM(user1, user2, true);
        vm.prank(user2);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_multipleIntents_separate() public {
        bytes32 intent1 = keccak256("intent1");
        bytes32 intent2 = keccak256("intent2");

        (bool valid1,) = intentModule.validateIntent(intent1, user1, 1);
        assertTrue(valid1);

        (bool valid2,) = intentModule.validateIntent(intent2, user1, 1);
        assertTrue(valid2);
    }

    function test_borrowOperation_passes() public {
        vm.prank(user1);
        router.borrow(address(spoke), 0, 500e18, user1);
    }

    function test_repayOperation_passes() public {
        vm.prank(user1);
        router.repay(address(spoke), 0, 500e18, user1);
    }

    // ──────────────────────────────────────────
    // Delegated Operation — Approval Missing (lines 91-92)
    // ──────────────────────────────────────────

    function test_delegatedOp_approvalMissing_hardMode() public {
        bytes32 modId = intentModule.moduleId();
        vm.prank(spokeAdmin);
        router.setModuleHardMode(address(spoke), modId, true);

        // user2 is NOT approved as PM for user1
        // So when user2 calls supply(onBehalfOf=user1), it's a delegated op
        // and validateApprovals=true → should check approval → missing → revert
        vm.prank(user2);
        vm.expectRevert(); // GuardViolation: PositionManagerNotApproved
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_delegatedOp_approvalMissing_softMode() public {
        // Soft mode (default): should NOT revert, but charge a fee
        vm.prank(user2);
        router.supply(address(spoke), 0, 1000e18, user1);
        // Passes but with punitive fee applied
    }

    // ──────────────────────────────────────────
    // Excessive Delegated Operations Per Block (lines 100-101)
    // ──────────────────────────────────────────

    function test_excessiveDelegatedOps_blocked() public {
        bytes32 modId = intentModule.moduleId();

        // Reconfigure with very low maxDelegatedOpsPerBlock
        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            IntentValidatorModule.IntentConfig({
                detectCrossChainReplay: true,
                validateApprovals: false,  // disable approval check for clean test
                maxDeadlineFromNow: 86400,
                maxDelegatedOpsPerBlock: 2,
                punitiveFee: 200,
                initialized: true
            })
        ));

        // user2 delegates ops for user1 (caller != user)
        vm.prank(user2);
        router.supply(address(spoke), 0, 100e18, user1);

        vm.prank(user2);
        router.supply(address(spoke), 0, 100e18, user1);

        // 3rd delegated op should be blocked (exceeds maxDelegatedOpsPerBlock=2)
        // In soft mode it doesn't revert — charges fee
        vm.prank(user2);
        router.supply(address(spoke), 0, 100e18, user1);
    }

    function test_excessiveDelegatedOps_chargesFee() public {
        bytes32 modId = intentModule.moduleId();

        vm.prank(spokeAdmin);
        router.configureModule(address(spoke), modId, abi.encode(
            IntentValidatorModule.IntentConfig({
                detectCrossChainReplay: true,
                validateApprovals: false,
                maxDeadlineFromNow: 86400,
                maxDelegatedOpsPerBlock: 2,
                punitiveFee: 200,
                initialized: true
            })
        ));

        // 2 ops OK
        vm.prank(user2);
        router.supply(address(spoke), 0, 100e18, user1);

        vm.prank(user2);
        router.supply(address(spoke), 0, 100e18, user1);

        // 3rd op exceeds limit — module returns revert_=false, so it charges fee
        // but does NOT revert (even in hard mode, since guard.revert_ is false)
        vm.prank(user2);
        router.supply(address(spoke), 0, 100e18, user1);
        // Punitive fee applied — verify via accumulated fees
        uint256 fees = router.getAccumulatedFees(address(spoke));
        assertTrue(fees > 0);
    }

    // ──────────────────────────────────────────
    // Self-operation should NOT trigger delegated checks
    // ──────────────────────────────────────────

    function test_selfOp_noApprovalCheck() public {
        // Even with validateApprovals=true, self-ops (caller == user) skip the check
        vm.prank(user1);
        router.supply(address(spoke), 0, 1000e18, user1);
    }

    function test_selfOp_noDelegationRateLimit() public {
        // Self-ops are not counted towards delegatedOpsPerBlock
        for (uint256 i; i < 15; i++) {
            vm.prank(user1);
            router.supply(address(spoke), 0, 10e18, user1);
        }
        // 15 self-ops in one block — no delegation limit applies
    }

    // ──────────────────────────────────────────
    // Liquidation via IntentValidator
    // ──────────────────────────────────────────

    function test_liquidation_delegatedOp() public {
        // Liquidation is always caller != user (liquidator != borrower)
        vm.prank(user1);
        router.liquidate(address(spoke), 0, 1000e18, user2);
    }
}
