// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import {AaveShieldRouter} from "../../src/AaveShieldRouter.sol";
import {IAaveShieldModule} from "../../src/interfaces/IAaveShieldModule.sol";
import {IHubReader} from "../../src/interfaces/IHubReader.sol";
import {SpokePermissions} from "../../src/interfaces/Types.sol";
import {MockHub} from "./MockHub.sol";
import {MockSpoke} from "./MockSpoke.sol";
import {MockOracle} from "./MockOracle.sol";

/// @title AaveShieldTestBase — Shared setUp and helpers for all AaveShield tests
abstract contract AaveShieldTestBase is Test {
    AaveShieldRouter public router;
    MockHub public hub;
    MockSpoke public spoke;
    MockOracle public oracle;

    address public owner = address(0xA11CE);
    address public treasury = address(0xFEE);
    address public spokeAdmin = address(0xAD);
    address public user1 = address(0x1);
    address public user2 = address(0x2);
    address public attacker = address(0xBAD);

    function setUp() public virtual {
        // Deploy mocks
        hub = new MockHub();
        spoke = new MockSpoke();
        oracle = new MockOracle();

        // Wire spoke → hub
        spoke.setHub(address(hub));
        hub.setSpokeData(address(spoke), makeSpokeData(true, false, 0));

        // Set up a default asset in hub
        hub.setAsset(0, defaultAsset());
        hub.setAssetLiquidity(0, 100_000_000e18);

        // Set default oracle price
        oracle.setPrice(0, 1e8); // $1.00

        // Deploy router
        vm.prank(owner);
        router = new AaveShieldRouter(owner, treasury);

        // Claim spoke admin
        vm.prank(spokeAdmin);
        router.claimSpokeAdmin(address(spoke));

        // Owner grants full permissions to spoke admin
        vm.prank(owner);
        router.setSpokeAdminPermissions(address(spoke), SpokePermissions({
            canEnableModules: true,
            canConfigureThresholds: true,
            canToggleHardMode: true,
            canSetCustomFees: true
        }));
    }

    // ──────────────────────────────────────────
    // Helpers
    // ──────────────────────────────────────────

    function makeSpokeData(bool isRegistered, bool isHalted, uint256 assetId)
        internal pure returns (IHubReader.SpokeData memory)
    {
        return IHubReader.SpokeData({
            isRegistered: isRegistered,
            isHalted: isHalted,
            assetId: assetId
        });
    }

    function defaultAsset() internal pure returns (IHubReader.Asset memory) {
        return IHubReader.Asset({
            totalShares: 50_000_000e18,
            totalLiquidity: 100_000_000e18,
            premiumOffset: 0,
            premiumSharesDelta: 0,
            deficit: 0,
            cap: 200_000_000e18,
            lastUpdateTimestamp: 0,
            drawnIndex: 1e27,
            unbackedIndex: 1e27,
            interestRateStrategy: address(0),
            underlying: address(0xAAAA),
            active: true
        });
    }

    function registerAndEnableModule(IAaveShieldModule module) internal {
        // Cache moduleId to avoid vm.prank being consumed by the external moduleId() call
        bytes32 modId = module.moduleId();

        vm.prank(owner);
        router.registerModule(address(module));

        vm.prank(spokeAdmin);
        router.enableModule(address(spoke), modId);
    }
}
