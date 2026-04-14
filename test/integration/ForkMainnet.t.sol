// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
import {AaveShieldRouter} from "../../src/AaveShieldRouter.sol";
import {IAaveShieldModule} from "../../src/interfaces/IAaveShieldModule.sol";
import {SpokePermissions} from "../../src/interfaces/Types.sol";

import {HubInvariantModule} from "../../src/modules/HubInvariantModule.sol";
import {OracleValidatorModule} from "../../src/modules/OracleValidatorModule.sol";
import {LiquidationGuardModule} from "../../src/modules/LiquidationGuardModule.sol";
import {FlashLoanShieldModule} from "../../src/modules/FlashLoanShieldModule.sol";
import {UtilizationBreakerModule} from "../../src/modules/UtilizationBreakerModule.sol";
import {PositionGuardModule} from "../../src/modules/PositionGuardModule.sol";
import {PremiumValidatorModule} from "../../src/modules/PremiumValidatorModule.sol";
import {IntentValidatorModule} from "../../src/modules/IntentValidatorModule.sol";

/// @title IAaveV4Spoke — Minimal interface matching real Aave V4 Spoke on mainnet
interface IAaveV4Spoke {
    struct UserAccountData {
        uint256 riskPremium;
        uint256 avgCollateralFactor;
        uint256 healthFactor;
        uint256 totalCollateralValue;
        uint256 totalDebtValueRay;
        uint256 activeCollateralCount;
        uint256 borrowCount;
    }

    function getUserAccountData(address user) external view returns (UserAccountData memory);
    function getReserveCount() external view returns (uint256);
    function isPositionManagerActive(address pm) external view returns (bool);
    function isPositionManager(address user, address pm) external view returns (bool);
    function ORACLE() external view returns (address);
}

/// @title IAaveV4Hub — Minimal interface matching real Aave V4 Hub on mainnet
interface IAaveV4Hub {
    function getAssetLiquidity(uint256 assetId) external view returns (uint256);
    function getAssetDeficitRay(uint256 assetId) external view returns (uint256);
    function getAddedShares(uint256 assetId) external view returns (uint256);
    function getAssetCount() external view returns (uint256);
    function getAssetDrawnShares(uint256 assetId) external view returns (uint256);
    function isSpokeListed(uint256 assetId, address spoke) external view returns (bool);
}

/// @title IAaveV4Oracle — Minimal interface matching real Aave V4 Oracle on mainnet
interface IAaveV4Oracle {
    function getReservePrice(uint256 reserveId) external view returns (uint256);
    function decimals() external view returns (uint8);
}

/// @title ForkMainnetTest
/// @notice Integration tests that deploy AaveShield on a mainnet fork and verify
///         it can read real Aave V4 state. Requires MAINNET_RPC_URL env var.
///
/// Usage:
///   forge test --match-contract ForkMainnetTest --fork-url $MAINNET_RPC_URL -vvv
contract ForkMainnetTest is Test {

    // ══════════════════════════════════════════
    // Real Aave V4 Mainnet Addresses (April 2026)
    // ══════════════════════════════════════════

    address constant CORE_HUB     = 0xCca852Bc40e560adC3b1Cc58CA5b55638ce826c9;
    address constant PLUS_HUB     = 0x06002e9c4412CB7814a791eA3666D905871E536A;
    address constant PRIME_HUB    = 0x943827DCA022D0F354a8a8c332dA1e5Eb9f9F931;

    address constant MAIN_SPOKE       = 0x94e7A5dCbE816e498b89aB752661904E2F56c485;
    address constant BLUECHIP_SPOKE   = 0x973a023A77420ba610f06b3858aD991Df6d85A08;

    address constant CONFIG_PM  = 0x51305839CE822a7b4b12AA7D86eA7005052d575c;
    address constant GIVER_PM   = 0x17A54b8d6D9C68e7fa1C7112AC998EA1BA51d11e;
    address constant TAKER_PM   = 0x6c044c0D3801499bCAbfAd458B70880bc518e9F7;

    // ══════════════════════════════════════════
    // AaveShield Contracts (deployed on fork)
    // ══════════════════════════════════════════

    AaveShieldRouter public router;
    HubInvariantModule public hubInvariant;
    OracleValidatorModule public oracleValidator;
    LiquidationGuardModule public liquidationGuard;
    FlashLoanShieldModule public flashLoanShield;
    UtilizationBreakerModule public utilizationBreaker;
    PositionGuardModule public positionGuard;
    PremiumValidatorModule public premiumValidator;
    IntentValidatorModule public intentValidator;

    address deployer = address(0xDE9);
    address treasury = address(0xFEE);
    address spokeAdmin = address(0xAD1);

    function setUp() public {
        // Deploy AaveShield on the fork
        vm.startPrank(deployer);
        router = new AaveShieldRouter(deployer, treasury);

        hubInvariant = new HubInvariantModule();
        oracleValidator = new OracleValidatorModule();
        liquidationGuard = new LiquidationGuardModule();
        flashLoanShield = new FlashLoanShieldModule();
        utilizationBreaker = new UtilizationBreakerModule();
        positionGuard = new PositionGuardModule();
        premiumValidator = new PremiumValidatorModule();
        intentValidator = new IntentValidatorModule();

        router.registerModule(address(hubInvariant));
        router.registerModule(address(oracleValidator));
        router.registerModule(address(liquidationGuard));
        router.registerModule(address(flashLoanShield));
        router.registerModule(address(utilizationBreaker));
        router.registerModule(address(positionGuard));
        router.registerModule(address(premiumValidator));
        router.registerModule(address(intentValidator));
        vm.stopPrank();

        // Spoke admin setup
        vm.prank(spokeAdmin);
        router.claimSpokeAdmin(MAIN_SPOKE);

        vm.prank(deployer);
        router.setSpokeAdminPermissions(MAIN_SPOKE, SpokePermissions({
            canEnableModules: true,
            canConfigureThresholds: true,
            canToggleHardMode: true,
            canSetCustomFees: true
        }));
    }

    // ══════════════════════════════════════════
    // 1. Verify AaveShield deploys correctly on mainnet fork
    // ══════════════════════════════════════════

    function test_deployment_onFork() public view {
        assertEq(router.owner(), deployer);
        assertEq(router.treasury(), treasury);
        assertTrue(address(router) != address(0));
    }

    function test_allModulesRegistered() public view {
        bytes32[8] memory ids = [
            hubInvariant.moduleId(),
            oracleValidator.moduleId(),
            liquidationGuard.moduleId(),
            flashLoanShield.moduleId(),
            utilizationBreaker.moduleId(),
            positionGuard.moduleId(),
            premiumValidator.moduleId(),
            intentValidator.moduleId()
        ];

        for (uint256 i; i < 8; i++) {
            assertTrue(router.moduleRegistry(ids[i]) != address(0));
        }
    }

    // ══════════════════════════════════════════
    // 2. Read real Aave V4 Hub state
    // ══════════════════════════════════════════

    function test_readCoreHub_assetCount() public view {
        IAaveV4Hub hub = IAaveV4Hub(CORE_HUB);
        uint256 count = hub.getAssetCount();
        console.log("Core Hub asset count:", count);
        assertTrue(count > 0, "Core Hub should have assets");
    }

    function test_readCoreHub_liquidity() public view {
        IAaveV4Hub hub = IAaveV4Hub(CORE_HUB);
        uint256 count = hub.getAssetCount();

        for (uint256 i; i < count && i < 5; i++) {
            uint256 liquidity = hub.getAssetLiquidity(i);
            uint256 deficit = hub.getAssetDeficitRay(i);
            uint256 shares = hub.getAddedShares(i);
            console.log("Asset", i);
            console.log("  liquidity:", liquidity, "deficit:", deficit);
        }
    }

    function test_readPlusHub_assetCount() public view {
        IAaveV4Hub hub = IAaveV4Hub(PLUS_HUB);
        uint256 count = hub.getAssetCount();
        console.log("Plus Hub asset count:", count);
        assertTrue(count > 0, "Plus Hub should have assets");
    }

    // ══════════════════════════════════════════
    // 3. Read real Aave V4 Spoke state
    // ══════════════════════════════════════════

    function test_readMainSpoke_reserveCount() public view {
        IAaveV4Spoke spoke = IAaveV4Spoke(MAIN_SPOKE);
        uint256 count = spoke.getReserveCount();
        console.log("Main Spoke reserve count:", count);
        assertTrue(count > 0, "Main Spoke should have reserves");
    }

    function test_readMainSpoke_oracle() public view {
        IAaveV4Spoke spoke = IAaveV4Spoke(MAIN_SPOKE);
        address oracleAddr = spoke.ORACLE();
        console.log("Main Spoke Oracle:", oracleAddr);
        assertTrue(oracleAddr != address(0), "Oracle should be set");
    }

    function test_readMainSpoke_positionManagers() public view {
        IAaveV4Spoke spoke = IAaveV4Spoke(MAIN_SPOKE);

        bool configActive = spoke.isPositionManagerActive(CONFIG_PM);
        bool giverActive = spoke.isPositionManagerActive(GIVER_PM);
        bool takerActive = spoke.isPositionManagerActive(TAKER_PM);

        console.log("ConfigPM active:", configActive);
        console.log("GiverPM active:", giverActive);
        console.log("TakerPM active:", takerActive);

        // Verify known PMs are active
        assertTrue(configActive, "ConfigPM should be active");
        assertTrue(giverActive, "GiverPM should be active");
        assertTrue(takerActive, "TakerPM should be active");

        // AaveShield is NOT yet a PM (needs governance)
        bool aaveShieldActive = spoke.isPositionManagerActive(address(router));
        assertFalse(aaveShieldActive, "AaveShield should not be a PM yet");
    }

    // ══════════════════════════════════════════
    // 4. Read real Oracle prices
    // ══════════════════════════════════════════

    function test_readOracle_prices() public view {
        IAaveV4Spoke spoke = IAaveV4Spoke(MAIN_SPOKE);
        IAaveV4Oracle oracle = IAaveV4Oracle(spoke.ORACLE());

        uint8 dec = oracle.decimals();
        console.log("Oracle decimals:", dec);
        assertEq(dec, 8, "Oracle should use 8 decimals");

        uint256 reserveCount = spoke.getReserveCount();
        for (uint256 i; i < reserveCount && i < 5; i++) {
            uint256 price = oracle.getReservePrice(i);
            console.log("Reserve %d price: %d (8 decimals)", i, price);
            assertTrue(price > 0, "Price should be non-zero");
        }
    }

    // ══════════════════════════════════════════
    // 5. Enable and configure modules for the real Main Spoke
    // ══════════════════════════════════════════

    function test_enableModules_forMainSpoke() public {
        IAaveV4Spoke spoke = IAaveV4Spoke(MAIN_SPOKE);
        address oracleAddr = spoke.ORACLE();

        bytes32[8] memory ids = [
            hubInvariant.moduleId(),
            oracleValidator.moduleId(),
            liquidationGuard.moduleId(),
            flashLoanShield.moduleId(),
            utilizationBreaker.moduleId(),
            positionGuard.moduleId(),
            premiumValidator.moduleId(),
            intentValidator.moduleId()
        ];

        // Enable all modules
        vm.startPrank(spokeAdmin);
        for (uint256 i; i < 8; i++) {
            router.enableModule(MAIN_SPOKE, ids[i]);
        }

        // Configure OracleValidator with real oracle
        router.configureModule(MAIN_SPOKE, ids[1], abi.encode(
            OracleValidatorModule.OracleConfig({
                oracle: oracleAddr,
                maxStalenessSeconds: 3600,
                emaDeviationThresholdBps: 500,
                emaAlphaWad: 0.1e18,
                emaHalfLifeSeconds: 3600,
                intraBlockDeviationBps: 1000,
                punitiveFee: 200,
                initialized: true
            })
        ));

        // Configure HubInvariant with real Core Hub
        router.configureModule(MAIN_SPOKE, ids[0], abi.encode(
            HubInvariantModule.HubInvariantConfig({
                hub: CORE_HUB,
                liquidityEpsilonBps: 10,
                shareEpsilonBps: 50,
                maxDeficitRatio: 1000,
                maxPremiumOffset: 1e27,
                punitiveFee: 500,
                initialized: true
            })
        ));

        // Configure FlashLoanShield
        router.configureModule(MAIN_SPOKE, ids[3], abi.encode(
            FlashLoanShieldModule.FlashLoanConfig({
                maxSameBlockSupplyWithdraw: 1_000_000e18,
                maxOperationsPerBlock: 5,
                maxReservesPerBlock: 3,
                detectSupplyAndBorrow: true,
                detectSupplyAndWithdraw: true,
                detectCrossAddressLiquidation: true,
                punitiveFee: 100,
                initialized: true
            })
        ));

        // Configure LiquidationGuard
        router.configureModule(MAIN_SPOKE, ids[2], abi.encode(
            LiquidationGuardModule.LiquidationConfig({
                maxCollateralToDebtRatioBps: 12000,
                minLiquidationAmountUsd: 100e18,
                maxLiquidationsPerBlock: 3,
                minPostLiquidationHF: 1e18,
                punitiveFee: 300,
                initialized: true
            })
        ));

        // Configure UtilizationBreaker with real Hub
        router.configureModule(MAIN_SPOKE, ids[4], abi.encode(
            UtilizationBreakerModule.UtilizationConfig({
                softBreakerBps: 8500,
                hardBreakerBps: 9500,
                maxVelocityBpsPerHour: 2000,
                sweepRateLimitPerWindow: 10_000_000e18,
                sweepWindowSeconds: 3600,
                softBreakerFee: 50,
                punitiveFee: 500,
                hub: CORE_HUB,
                initialized: true
            })
        ));

        // Configure PositionGuard
        router.configureModule(MAIN_SPOKE, ids[5], abi.encode(
            PositionGuardModule.PositionGuardConfig({
                maxPositionChangeBps: 5000,
                rateLimitWindowSeconds: 3600,
                whaleThresholdUsd: 10_000_000e18,
                whaleMaxChangeBps: 500,
                punitiveFee: 200,
                initialized: true
            })
        ));

        // Configure PremiumValidator with real Hub
        router.configureModule(MAIN_SPOKE, ids[6], abi.encode(
            PremiumValidatorModule.PremiumConfig({
                hub: CORE_HUB,
                maxOffsetDelta: 1e25,
                maxSharesDelta: 1e25,
                maxDeficitReportsPerWindow: 5,
                deficitWindowSeconds: 3600,
                maxDeficitAmountPerReport: 1_000_000e18,
                punitiveFee: 300,
                blockHaltedSpokePremium: true,
                initialized: true
            })
        ));

        // Configure IntentValidator
        router.configureModule(MAIN_SPOKE, ids[7], abi.encode(
            IntentValidatorModule.IntentConfig({
                detectCrossChainReplay: true,
                validateApprovals: true,
                maxDeadlineFromNow: 86400,
                maxDelegatedOpsPerBlock: 10,
                punitiveFee: 200,
                initialized: true
            })
        ));
        vm.stopPrank();

        // Verify all modules enabled
        for (uint256 i; i < 8; i++) {
            assertTrue(
                router.isModuleEnabled(MAIN_SPOKE, ids[i]),
                "Module should be enabled"
            );
        }
    }

    // ══════════════════════════════════════════
    // 6. Verify spoke-hub linkage on multiple spokes
    // ══════════════════════════════════════════

    function test_readBluechipSpoke() public view {
        IAaveV4Spoke spoke = IAaveV4Spoke(BLUECHIP_SPOKE);
        uint256 count = spoke.getReserveCount();
        console.log("Bluechip Spoke reserve count:", count);
        assertTrue(count > 0, "Bluechip Spoke should have reserves");

        address oracleAddr = spoke.ORACLE();
        console.log("Bluechip Spoke Oracle:", oracleAddr);
        assertTrue(oracleAddr != address(0));
    }

    // ══════════════════════════════════════════
    // 7. Gas estimation: full deployment cost
    // ══════════════════════════════════════════

    function test_deploymentGas() public {
        uint256 gasBefore = gasleft();

        AaveShieldRouter r = new AaveShieldRouter(deployer, treasury);
        HubInvariantModule m1 = new HubInvariantModule();
        OracleValidatorModule m2 = new OracleValidatorModule();
        LiquidationGuardModule m3 = new LiquidationGuardModule();
        FlashLoanShieldModule m4 = new FlashLoanShieldModule();
        UtilizationBreakerModule m5 = new UtilizationBreakerModule();
        PositionGuardModule m6 = new PositionGuardModule();
        PremiumValidatorModule m7 = new PremiumValidatorModule();
        IntentValidatorModule m8 = new IntentValidatorModule();

        uint256 gasAfter = gasleft();
        uint256 deployGas = gasBefore - gasAfter;

        console.log("Total deployment gas (9 contracts):", deployGas);
        console.log("Estimated cost at 10 gwei: %d wei", deployGas * 10 gwei);
        console.log("Estimated cost at 20 gwei: %d wei", deployGas * 20 gwei);

        // Suppress unused variable warnings
        assertTrue(address(r) != address(0));
        assertTrue(address(m1) != address(0));
        assertTrue(address(m2) != address(0));
        assertTrue(address(m3) != address(0));
        assertTrue(address(m4) != address(0));
        assertTrue(address(m5) != address(0));
        assertTrue(address(m6) != address(0));
        assertTrue(address(m7) != address(0));
        assertTrue(address(m8) != address(0));
    }

    // ══════════════════════════════════════════
    // 8. Verify AaveShield router sizes are under limit
    // ══════════════════════════════════════════

    function test_contractSizes() public view {
        uint256 routerSize = address(router).code.length;
        console.log("Router bytecode size:", routerSize);
        assertTrue(routerSize < 24576, "Router must be under 24KB");
        assertTrue(routerSize > 0, "Router should have code");

        uint256 totalSize = routerSize;
        address[8] memory modules = [
            address(hubInvariant),
            address(oracleValidator),
            address(liquidationGuard),
            address(flashLoanShield),
            address(utilizationBreaker),
            address(positionGuard),
            address(premiumValidator),
            address(intentValidator)
        ];

        for (uint256 i; i < 8; i++) {
            uint256 size = modules[i].code.length;
            assertTrue(size < 24576, "Module must be under 24KB");
            totalSize += size;
        }

        console.log("Total bytecode size (all 9 contracts): %d bytes", totalSize);
    }
}
