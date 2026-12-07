// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ICreate3d} from "../src/interfaces/ICreate3d.sol";
import {IXERC20} from "../src/interfaces/IXERC20.sol";
import {SpinBridge} from "../src/SpinBridge.sol";
import {SpinBridgeMessage} from "../src/SpinBridgeMessage.sol";
import {SpinXERC20} from "../src/token/SpinXERC20.sol";
import {SpinXERC20Factory} from "../src/token/SpinXERC20Factory.sol";
import {SpinXERC20Lockbox} from "../src/token/SpinXERC20Lockbox.sol";
import {SpinXERC20Create3dFactory} from "../src/token/SpinXERC20Create3dFactory.sol";
import {MockStable, MockCanonical} from "../test/mocks/MockTokens.sol";
import {Attesters} from "../test/utils/Attesters.sol";

/// @dev Run with `FOUNDRY_PROFILE=create3d forge test`: the canonical Create3d bytecode uses PUSH0, which the
///      default (london) profile's EVM does not have. Every test here runs against the PUBLISHED Create3d
///      creation code (artifacts/create3d/Create3d.json), placed at its canonical address.
contract SpinXERC20Create3dFactoryTest is Test {
    using SpinBridgeMessage for SpinBridgeMessage.Message;

    address internal constant NICK_CREATE2 = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    address internal constant CANONICAL = 0xa5A2581d564248801cc5e06DbB764c99c170320A;
    bytes32 internal constant CREATE3D_FACTORY_SALT = keccak256("deltaverse.create3d.v1");
    bytes32 internal constant RUNTIME_HASH =
        0xf037271d4209e2a2207589c8f7029da6ef29a4c7f833190d4d936e91d3f663a7;

    // The vectors deploy/token-selftest.mjs pins too (deployer bankon.eth, SALT_TAG spinbridge.v1).
    address internal constant D = 0x10f7Ee226B16bea7f365Dc1eDEF159Fc1957D169;
    address internal constant V_ADDRESS_OF = 0x8dC7ED11F09a8B903847dD5d6B8FC3F56Fc17A5A;
    address internal constant V_FACTORY = 0x3E297B24d242Cd014573C6ddC845c67F3D0A178A;
    address internal constant V_XSCI = 0x7994F9aee09350376F65CAC6CFde68eE24b4921E;
    address internal constant V_XSCI_LOCKBOX = 0x95808355A8526152b585b282a3CceD61E5993596;
    address internal constant V_XWAR = 0x9c3430Bd19a680cc33303bB5FD9deF503Ed32599;
    address internal constant SCIENTIFIC = 0x99999923fAb5D50Df0F3b2F89a49d18EC82Bea79;

    bytes32 internal constant S_FACTORY = keccak256(abi.encodePacked("spinbridge.v1", ".create3d-factory"));
    bytes32 internal constant S_TOKEN = keccak256(abi.encodePacked("spinbridge.v1", ".token"));
    bytes32 internal constant S_LOCKBOX = keccak256(abi.encodePacked("spinbridge.v1", ".lockbox"));

    ICreate3d internal c3 = ICreate3d(CANONICAL);
    SpinXERC20Create3dFactory internal factory;

    address internal owner = address(0x0E1);
    address internal bridge = address(0xB41D6E);
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    address[] internal none;
    uint256[] internal noneU;

    function _artifact() internal view returns (bytes memory) {
        return vm.parseJsonBytes(vm.readFile("artifacts/create3d/Create3d.json"), ".bytecode");
    }

    function setUp() public {
        bytes memory init = _artifact();
        address at;
        assembly {
            at := create(0, add(init, 0x20), mload(init))
        }
        require(at != address(0), "artifact did not deploy");
        vm.etch(CANONICAL, at.code);

        vm.prank(D);
        factory = SpinXERC20Create3dFactory(
            c3.deploy(
                S_FACTORY,
                abi.encodePacked(type(SpinXERC20Create3dFactory).creationCode, abi.encode(CANONICAL))
            )
        );
    }

    function _deploy(
        address deployer,
        string memory name,
        string memory symbol,
        uint8 dec,
        bytes32 salt,
        address owner_
    ) internal returns (SpinXERC20) {
        vm.prank(deployer);
        return SpinXERC20(factory.deployXERC20(name, symbol, dec, salt, owner_, none, noneU, noneU));
    }

    /* ─────────── Create3d itself ─────────── */

    function test_Artifact_isTheCanonicalCreate3d() public view {
        address viaNick = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff), NICK_CREATE2, CREATE3D_FACTORY_SALT, keccak256(_artifact())
                        )
                    )
                )
            )
        );
        assertEq(viaNick, CANONICAL, "the artifact does not land at the canonical address");
        assertEq(CANONICAL.codehash, RUNTIME_HASH, "the artifact's runtime is not the recorded one");
        assertEq(factory.CREATE3D_RUNTIME_HASH(), RUNTIME_HASH);
        assertEq(address(factory.CREATE3D()), CANONICAL);
    }

    function test_Constructor_refusesAnythingThatIsNotCreate3d() public {
        vm.expectRevert(SpinXERC20Create3dFactory.NotCreate3d.selector);
        new SpinXERC20Create3dFactory(address(0xC0DE));
        vm.expectRevert(SpinXERC20Create3dFactory.NotCreate3d.selector);
        new SpinXERC20Create3dFactory(address(this)); // has code, wrong code
    }

    /* ─────────── the address ─────────── */

    function test_PinnedVectors_matchTheOffChainPredictor() public {
        assertEq(c3.addressOf(D, keccak256("spinbridge.vector")), V_ADDRESS_OF);
        assertEq(address(factory), V_FACTORY);
        assertEq(factory.computeXERC20Address(D, "xSCI", 18, S_TOKEN), V_XSCI);
        assertEq(factory.computeXERC20Address(D, "xwAR", 12, S_TOKEN), V_XWAR);
        assertEq(factory.computeLockboxAddress(V_XSCI, SCIENTIFIC, S_LOCKBOX), V_XSCI_LOCKBOX);
        assertEq(address(_deploy(D, "SPIN xSCI", "xSCI", 18, S_TOKEN, owner)), V_XSCI);
        assertEq(address(_deploy(D, "SPIN xwAR", "xwAR", 12, S_TOKEN, owner)), V_XWAR);
    }

    function test_Address_doesNotDependOnNameOwnerOrLimits() public {
        uint256 snap = vm.snapshotState();
        address a = address(_deploy(D, "SPIN xSCI", "xSCI", 18, S_TOKEN, owner));
        vm.revertToState(snap);

        address[] memory bridges = new address[](1);
        uint256[] memory lim = new uint256[](1);
        bridges[0] = bridge;
        lim[0] = 7e18;
        vm.prank(D);
        address b =
            factory.deployXERC20("another name entirely", "xSCI", 18, S_TOKEN, alice, bridges, lim, lim);

        assertEq(a, b);
        assertEq(SpinXERC20(b).name(), "another name entirely");
        assertEq(SpinXERC20(b).owner(), alice);
    }

    function test_Address_commitsToDeployerSaltSymbolAndDecimals() public view {
        address base = factory.computeXERC20Address(D, "xSCI", 18, S_TOKEN);
        assertTrue(base != factory.computeXERC20Address(alice, "xSCI", 18, S_TOKEN), "deployer");
        assertTrue(base != factory.computeXERC20Address(D, "xSCI", 18, bytes32("other")), "salt");
        assertTrue(base != factory.computeXERC20Address(D, "xSCi", 18, S_TOKEN), "symbol");
        assertTrue(base != factory.computeXERC20Address(D, "xSCI", 12, S_TOKEN), "decimals");
    }

    function testFuzz_ComputeAddress_isWhereTheTokenLands(
        address deployer,
        bytes32 salt,
        uint8 dec,
        string memory symbol
    ) public {
        vm.assume(deployer != address(0));
        address predicted = factory.computeXERC20Address(deployer, symbol, dec, salt);
        SpinXERC20 t = _deploy(deployer, "n", symbol, dec, salt, owner);
        assertEq(address(t), predicted);
        assertEq(t.decimals(), dec);
        assertEq(t.symbol(), symbol);
    }

    function test_AnotherDeployer_cannotOccupyOurAddress() public {
        address ours = factory.computeXERC20Address(D, "xSCI", 18, S_TOKEN);
        SpinXERC20 theirs = _deploy(address(0xBAD), "SPIN xSCI", "xSCI", 18, S_TOKEN, address(0xBAD));
        assertTrue(address(theirs) != ours);
        assertEq(ours.code.length, 0);
        assertEq(address(_deploy(D, "SPIN xSCI", "xSCI", 18, S_TOKEN, owner)), ours);
    }

    function test_SecondDeploy_toTheSameAddress_reverts() public {
        address t = address(_deploy(D, "SPIN xSCI", "xSCI", 18, S_TOKEN, owner));
        vm.prank(D);
        vm.expectRevert(abi.encodeWithSignature("AlreadyDeployed(address)", t));
        factory.deployXERC20("a different name", "xSCI", 18, S_TOKEN, owner, none, noneU, noneU);
    }

    /* ─────────── the token it deploys ─────────── */

    function test_Deploy_seedsLimits_thenHandsTheTokenToItsOwner() public {
        address[] memory bridges = new address[](2);
        uint256[] memory mints = new uint256[](2);
        uint256[] memory burns = new uint256[](2);
        (bridges[0], mints[0], burns[0]) = (bridge, 1_000e18, 900e18);
        (bridges[1], mints[1], burns[1]) = (address(0xB2), 5e18, 0);
        vm.prank(D);
        SpinXERC20 t =
            SpinXERC20(factory.deployXERC20("SPIN xSCI", "xSCI", 18, S_TOKEN, owner, bridges, mints, burns));

        assertEq(t.owner(), owner);
        assertEq(t.FACTORY(), address(factory));
        assertEq(t.lockbox(), address(0));
        assertEq(t.mintingMaxLimitOf(bridge), 1_000e18);
        assertEq(t.burningMaxLimitOf(bridge), 900e18);
        assertEq(t.mintingMaxLimitOf(address(0xB2)), 5e18);

        // the deployer keeps nothing: only the owner sets limits from here on
        vm.prank(D);
        vm.expectRevert();
        t.setLimits(bridge, 1, 1);
        vm.prank(owner);
        t.setLimits(bridge, 1, 1);
    }

    function test_Deploy_refusesAnOwnerThatCouldNeverAct() public {
        vm.startPrank(D);
        vm.expectRevert(SpinXERC20Create3dFactory.InvalidOwner.selector);
        factory.deployXERC20("n", "s", 18, S_TOKEN, address(0), none, noneU, noneU);
        vm.expectRevert(SpinXERC20Create3dFactory.InvalidOwner.selector);
        factory.deployXERC20("n", "s", 18, S_TOKEN, address(factory), none, noneU, noneU);
        uint256[] memory one = new uint256[](1);
        vm.expectRevert(SpinXERC20Create3dFactory.LengthMismatch.selector);
        factory.deployXERC20("n", "s", 18, S_TOKEN, owner, none, one, noneU);
        vm.stopPrank();
    }

    /* ─────────── lockbox ─────────── */

    function test_Lockbox_ownerOnly_once_atThePredictedAddress_andOneForOne() public {
        SpinXERC20 t = _deploy(D, "SPIN USD", "USDs", 6, S_TOKEN, owner);
        MockStable usdc = new MockStable("USD Coin", "USDC", 6);
        address predicted = factory.computeLockboxAddress(address(t), address(usdc), S_LOCKBOX);

        vm.prank(D); // the deployer is not the owner
        vm.expectRevert(SpinXERC20Create3dFactory.NotTokenOwner.selector);
        factory.deployLockbox(address(t), address(usdc), S_LOCKBOX);

        vm.prank(owner);
        address lockbox = factory.deployLockbox(address(t), address(usdc), S_LOCKBOX);
        assertEq(lockbox, predicted);
        assertEq(t.lockbox(), lockbox);

        MockStable other = new MockStable("Worthless", "W", 6);
        vm.prank(owner);
        vm.expectRevert(IXERC20.IXERC20_LockboxAlreadySet.selector);
        factory.deployLockbox(address(t), address(other), S_LOCKBOX);

        usdc.mint(alice, 100e6);
        vm.startPrank(alice);
        usdc.approve(lockbox, 100e6);
        SpinXERC20Lockbox(lockbox).deposit(100e6);
        assertEq(t.balanceOf(alice), 100e6);
        t.approve(lockbox, 40e6);
        SpinXERC20Lockbox(lockbox).withdraw(40e6);
        vm.stopPrank();
        assertEq(usdc.balanceOf(alice), 40e6);
        assertEq(t.totalSupply(), usdc.balanceOf(lockbox));
    }

    function test_Lockbox_refusesAMissingCanonical_andMismatchedDecimals() public {
        SpinXERC20 t = _deploy(D, "SPIN xwAR", "xwAR", 12, S_TOKEN, owner);
        vm.startPrank(owner);
        vm.expectRevert(SpinXERC20Create3dFactory.NoCanonical.selector);
        factory.deployLockbox(address(t), address(0xDEAD01), S_LOCKBOX);
        MockStable eighteen = new MockStable("Eighteen", "E18", 18);
        vm.expectRevert(SpinXERC20Create3dFactory.DecimalsMismatch.selector);
        factory.deployLockbox(address(t), address(eighteen), S_LOCKBOX);
        vm.stopPrank();
        assertEq(t.lockbox(), address(0));
    }

    function test_Lockbox_refusesATokenOfAnotherFactory() public {
        SpinXERC20Factory create2Factory = new SpinXERC20Factory();
        address foreign =
            create2Factory.deployXERC20("SPIN USD", "USDs", 6, bytes32("s"), owner, none, noneU, noneU);
        MockStable usdc = new MockStable("USD Coin", "USDC", 6);
        vm.prank(owner);
        vm.expectRevert(); // Create3d.InitFailed is not reached: the token refuses setLockbox, the whole call reverts
        factory.deployLockbox(foreign, address(usdc), S_LOCKBOX);
        assertEq(SpinXERC20(foreign).lockbox(), address(0));
    }

    /* ─────────── through SpinBridge, end to end ─────────── */

    /// A canonical asset on chain A is locked, crosses, and is minted on chain B, with both xERC20s deployed by
    /// this factory. (One EVM cannot hold two tokens at one address, so B's token uses another salt here; the
    /// same-address property is the vectors above and scripts/e2e-token-anvil.sh.)
    uint256 internal constant A = 1001;
    uint256 internal constant B = 1002;
    SpinXERC20 internal tokenA;
    SpinXERC20 internal tokenB;
    SpinBridge internal bridgeA;
    SpinBridge internal bridgeB;
    MockCanonical internal canon;
    Attesters internal att;
    address internal lockboxA;

    function _twoChains() internal {
        att = new Attesters(5);

        vm.chainId(A);
        tokenA = _deploy(D, "SPIN xSCI", "xSCI", 18, S_TOKEN, owner);
        bridgeA = new SpinBridge(owner, att.all(), 3);
        canon = new MockCanonical(alice);
        vm.startPrank(owner);
        tokenA.setLimits(address(bridgeA), 1_000e18, 1_000e18);
        lockboxA = factory.deployLockbox(address(tokenA), address(canon), S_LOCKBOX);
        bridgeA.setLockbox(address(tokenA), lockboxA);
        vm.stopPrank();

        vm.chainId(B);
        tokenB = _deploy(D, "SPIN xSCI", "xSCI", 18, bytes32("chain-b"), owner);
        bridgeB = new SpinBridge(owner, att.all(), 3);
        vm.startPrank(owner);
        tokenB.setLimits(address(bridgeB), 1_000e18, 1_000e18);
        bridgeB.setPeer(A, address(bridgeA));
        bridgeB.setRoute(address(tokenB), A, address(tokenA));
        vm.stopPrank();

        vm.chainId(A);
        vm.startPrank(owner);
        bridgeA.setPeer(B, address(bridgeB));
        bridgeA.setRoute(address(tokenA), B, address(tokenB));
        vm.stopPrank();
    }

    function test_CanonicalCrossesAToB_throughSpinBridge() public {
        _twoChains();

        vm.startPrank(alice);
        canon.approve(address(bridgeA), 250e18);
        bytes32 opId = bridgeA.sendCanonical(address(tokenA), 250e18, B, bob);
        vm.stopPrank();
        assertEq(canon.balanceOf(lockboxA), 250e18, "locked");
        assertEq(tokenA.totalSupply(), 0, "burned on A");

        SpinBridgeMessage.Message memory m = SpinBridgeMessage.Message({
            srcChainId: A,
            srcBridge: address(bridgeA),
            dstChainId: B,
            dstBridge: address(bridgeB),
            srcToken: address(tokenA),
            dstToken: address(tokenB),
            sender: alice,
            recipient: bob,
            amount: 250e18,
            nonce: 0,
            payloadHash: bytes32(0)
        });
        assertEq(m.opId(), opId);

        vm.chainId(B);
        bytes[] memory sigs = att.sign(bridgeB, m, bridgeB.attesterEpoch(), att.idx3(0, 1, 2));
        bridgeB.deliver(m, sigs);
        assertEq(tokenB.balanceOf(bob), 250e18, "minted on B");
        assertTrue(bridgeB.delivered(opId));
    }
}
