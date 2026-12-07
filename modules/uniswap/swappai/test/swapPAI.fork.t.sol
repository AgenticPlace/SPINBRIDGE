// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.26;

// swapPAI against the LIVE Base Sepolia contracts on a fork (new work, 2026-12-05): the deployed CreditWell and basePAI,
// Circle's test USDC, and Uniswap v3 (SwapRouter02, QuoterV2, the USDC/WETH pools). Skipped when BASE_SEPOLIA_RPC is unset.
import "forge-std/Test.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {swapPAI} from "../src/swap_pai.sol";
import {Treasury} from "../src/treasury.sol";

interface IQuoterV2 {
    function quoteExactInput(bytes memory path, uint256 amountIn) external returns (uint256, uint160[] memory, uint32[] memory, uint256);
}

interface IWellT {
    function deposit(uint256, address) external returns (uint256);
}

contract Reenter {
    swapPAI zap;
    bytes path;

    constructor(swapPAI z, bytes memory p) {
        zap = z;
        path = p;
    }

    receive() external payable {
        zap.redeemAs(1e18, path, 0, address(this), true, block.timestamp); // must fail: ZAP/reentered
    }
}

contract swapPAIForkTest is Test {
    address constant WELL = 0xBD9d33b95F1998e2B6dabAd873f9067cE85ab979;
    address constant PAI = 0xeD02b6f99C2BA04EDf4A5c947B3D468B47De59aE;
    address constant USDC = 0x036CbD53842c5426634e7929541eC2318f3dCF7e;
    address constant ROUTER = 0x94cC0AaC535CCDB3C01d6787D6413C739ae12bc4; // SwapRouter02
    address constant QUOTER = 0xC5290058841028F1614F3A6F0F5816cAd0df5E27; // QuoterV2
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant OVERLORD = 0x10f7Ee226B16bea7f365Dc1eDEF159Fc1957D169; // bankon.eth
    Treasury treasury; // holds the phi fees; only the OVERLORD redeems
    uint256 constant GP = 1 gwei; // the gas price the tests run at, so the phi fee is not zero
    uint256 constant BUD = 0.001 ether; // sent for the phi fee; the rest comes back
    uint24 constant FEE = 3000; // the deepest USDC/WETH pool on Base Sepolia (read 2026-12-05)

    swapPAI zap;
    address me = makeAddr("me");
    address friend = makeAddr("friend");
    bytes outPath = abi.encodePacked(USDC, FEE, WETH);
    bytes inPath = abi.encodePacked(WETH, FEE, USDC);
    bool on;

    uint256 away;

    function setUp() public {
        string memory rpc = vm.envOr("BASE_SEPOLIA_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        away = ERC20(USDC).balanceOf(WELL) * 1e12 - ERC20(PAI).totalSupply(); // PAI on other chains or in flight
        on = true;
        treasury = new Treasury(OVERLORD);
        zap = new swapPAI(WELL, ROUTER, WETH, payable(address(treasury)));
        vm.txGasPrice(GP);
        deal(USDC, me, 100e6);
        vm.deal(me, 1 ether);
        vm.startPrank(me);
        ERC20(USDC).approve(WELL, 10e6);
        IWellT(WELL).deposit(10e6, me); // 10 PAI, the ordinary way
        ERC20(PAI).approve(address(zap), type(uint256).max);
        vm.stopPrank();
    }

    modifier forked() {
        if (!on) {
            vm.skip(true);
        }
        _;
    }

    function _backed() internal view {
        // PAI that crossed to other chains is backed here too, and no test moves it: the gap is fixed at the fork
        assertEq(ERC20(USDC).balanceOf(WELL) * 1e12, ERC20(PAI).totalSupply() + away, "well USDC != PAI here + PAI away");
        assertEq(ERC20(USDC).balanceOf(address(zap)), 0, "zap holds USDC");
        assertEq(ERC20(PAI).balanceOf(address(zap)), 0, "zap holds PAI");
        assertEq(ERC20(WETH).balanceOf(address(zap)), 0, "zap holds WETH");
        assertEq(address(zap).balance, 0, "zap holds ETH");
    }

    function _quote(bytes memory path, uint256 amt) internal returns (uint256 out) {
        (out,,,) = IQuoterV2(QUOTER).quoteExactInput(path, amt);
    }

    function test_redeemAs_eth_matches_the_market_quote() public forked {
        uint256 q = _quote(outPath, 2e6); // what 2 USDC buys on Uniswap right now
        uint256 supply = ERC20(PAI).totalSupply();
        uint256 ethBefore = friend.balance;
        vm.prank(me);
        uint256 out = zap.redeemAs{value: BUD}(2e18, outPath, q, friend, true, block.timestamp);
        assertEq(out, q, "received exactly the market quote for 2 USDC");
        assertEq(friend.balance - ethBefore, q);
        assertEq(ERC20(PAI).totalSupply(), supply - 2e18, "2 PAI burned");
        _backed();
    }

    function test_redeemAs_weth_token() public forked {
        uint256 q = _quote(outPath, 1e6);
        vm.prank(me);
        zap.redeemAs{value: BUD}(1e18, outPath, q, friend, false, block.timestamp);
        assertEq(ERC20(WETH).balanceOf(friend), q);
        _backed();
    }

    function test_redeemAs_reverts_below_minOut_and_nothing_moves() public forked {
        uint256 q = _quote(outPath, 1e6);
        uint256 bal = ERC20(PAI).balanceOf(me);
        vm.prank(me);
        vm.expectRevert();
        zap.redeemAs{value: BUD}(1e18, outPath, q + 1, me, true, block.timestamp);
        assertEq(ERC20(PAI).balanceOf(me), bal);
        _backed();
    }

    function test_payWith_eth_mints_exactly_the_usdc_bought() public forked {
        uint256 q = _quote(inPath, 0.001 ether); // USDC that 0.001 ETH buys
        uint256 before = ERC20(PAI).balanceOf(friend);
        vm.prank(me);
        uint256 paiOut = zap.payWith{value: 0.001 ether + BUD}(inPath, 0.001 ether, q * 1e12, friend, true, block.timestamp);
        assertEq(paiOut, q * 1e12, "1 PAI per USDC bought");
        assertEq(ERC20(PAI).balanceOf(friend) - before, q * 1e12);
        _backed();
    }

    function test_payWith_weth_token() public forked {
        deal(WETH, me, 0.01 ether);
        uint256 q = _quote(inPath, 0.001 ether);
        vm.startPrank(me);
        ERC20(WETH).approve(address(zap), 0.001 ether);
        uint256 paiOut = zap.payWith{value: BUD}(inPath, 0.001 ether, q * 1e12, me, false, block.timestamp);
        vm.stopPrank();
        assertEq(paiOut, q * 1e12);
        _backed();
    }

    function test_payWith_reverts_below_minPai() public forked {
        uint256 q = _quote(inPath, 0.001 ether);
        vm.prank(me);
        vm.expectRevert();
        zap.payWith{value: 0.001 ether + BUD}(inPath, 0.001 ether, (q + 1) * 1e12, me, true, block.timestamp);
        _backed();
    }

    function test_refusals() public forked {
        vm.startPrank(me);
        vm.expectRevert("SWAP/late");
        zap.redeemAs{value: BUD}(1e18, outPath, 0, me, true, block.timestamp - 1);
        vm.expectRevert("SWAP/path-start");
        zap.redeemAs{value: BUD}(1e18, inPath, 0, me, false, block.timestamp); // does not start in USDC
        vm.expectRevert("SWAP/path");
        zap.redeemAs{value: BUD}(1e18, abi.encodePacked(USDC, WETH), 0, me, false, block.timestamp); // malformed
        vm.expectRevert("SWAP/bad-args");
        zap.redeemAs{value: BUD}(1e18 + 1, outPath, 0, me, true, block.timestamp); // finer than USDC
        vm.expectRevert("SWAP/bad-args");
        zap.redeemAs{value: BUD}(1e18, outPath, 0, address(0), true, block.timestamp);
        vm.expectRevert("SWAP/path-end");
        zap.payWith{value: 1 + BUD}(outPath, 1, 0, me, true, block.timestamp); // does not end in USDC
        vm.expectRevert("SWAP/eth");
        zap.payWith{value: 0}(inPath, 1, 0, me, true, block.timestamp); // less than amountIn sent
        vm.expectRevert("SWAP/not-weth");
        zap.redeemAs{value: BUD}(1e18, abi.encodePacked(USDC, FEE, WETH, FEE, address(0xBEEF)), 0, me, true, block.timestamp);
        vm.stopPrank();
        vm.expectRevert("SWAP/only-weth");
        payable(address(zap)).transfer(1); // plain ETH is refused
        _backed();
    }

    function test_redeemAs_needs_the_callers_own_pai() public forked {
        vm.prank(friend); // holds no PAI, approved nothing
        vm.expectRevert();
        zap.redeemAs{value: BUD}(1e18, outPath, 0, friend, true, block.timestamp);
    }

    function test_reentry_from_the_eth_recipient_is_refused() public forked {
        Reenter r = new Reenter(zap, outPath);
        vm.prank(me);
        vm.expectRevert(); // the recipient re-enters on receiving ETH; the lock refuses, so the whole redeem reverts
        zap.redeemAs{value: BUD}(1e18, outPath, 0, address(r), true, block.timestamp);
        _backed();
    }

    function testFuzz_round_trip_keeps_the_well_whole(uint256 paiUnits, uint256 ethIn) public forked {
        paiUnits = bound(paiUnits, 1, 10e6); // up to the 10 PAI held, in USDC units
        ethIn = bound(ethIn, 1e12, 0.01 ether);
        vm.startPrank(me);
        zap.redeemAs{value: BUD}(paiUnits * 1e12, outPath, 0, me, true, block.timestamp);
        zap.payWith{value: ethIn + BUD}(inPath, ethIn, 0, me, true, block.timestamp);
        vm.stopPrank();
        _backed();
    }

    function test_phi_fee_goes_to_the_treasury_and_the_rest_comes_back() public forked {
        uint256 held = address(treasury).balance;
        uint256 mine = me.balance;
        vm.recordLogs();
        vm.prank(me);
        zap.redeemAs{value: BUD}(1e18, outPath, 0, friend, true, block.timestamp);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 gasFee;
        uint256 fee;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == keccak256("PhiFee(address,uint256,uint256)")) (gasFee, fee) = abi.decode(logs[i].data, (uint256, uint256));
        }
        assertGt(fee, 0, "a fee was charged");
        assertEq(fee, gasFee * 161803398874989485 / 1e18, "phi/10 of the gas fee");
        assertEq(address(treasury).balance - held, fee, "all of it is in the treasury contract");
        assertEq(treasury.received(), fee, "and the treasury counted it");
        vm.prank(me);
        vm.expectRevert(Treasury.NotOverlord.selector);
        treasury.redeem(payable(me), fee); // the payer cannot take it back
        vm.prank(OVERLORD);
        treasury.redeem(payable(friend), fee); // only the OVERLORD redeems
        assertEq(address(treasury).balance, 0);
        assertEq(mine - me.balance, fee, "the caller paid the fee and got the rest of the budget back");
        _backed();
    }

    function test_no_fee_sent_is_refused() public forked {
        vm.startPrank(me);
        vm.expectRevert("SWAP/fee");
        zap.redeemAs(1e18, outPath, 0, me, true, block.timestamp);
        vm.expectRevert("SWAP/fee");
        zap.payWith{value: 0.001 ether}(inPath, 0.001 ether, 0, me, true, block.timestamp); // the amount, but nothing for the fee
        vm.stopPrank();
        _backed();
    }

    function test_no_owner_no_setter() public forked {
        (bool ok,) = address(zap).call(abi.encodeWithSignature("owner()"));
        assertFalse(ok);
        assertEq(address(zap.well()), WELL);
        assertEq(address(zap.pai()), PAI);
        assertEq(address(zap.usdc()), USDC);
        assertEq(zap.treasury(), address(treasury));
    }
}
