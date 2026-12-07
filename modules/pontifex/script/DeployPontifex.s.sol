// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;
import {Script, console2} from "forge-std/Script.sol";
import {Pontifex} from "../src/core/Pontifex.sol";
import {Pons} from "../src/core/Pons.sol";
import {Troll} from "../src/core/Troll.sol";
import {Aerarium} from "../src/treasury/Aerarium.sol";
import {PontemAgglayer} from "../src/adapters/PontemAgglayer.sol";
import {Omnipons} from "../src/routers/Omnipons.sol";
import {IOmnipons} from "../src/interfaces/IOmnipons.sol";

/// @notice Mainnet deployment (per cypherpunk2048 standard: mainnet-only).
///         Foundry: forge script script/DeployPontifex.s.sol --rpc-url $ETHEREUM_RPC_URL --broadcast --verify
contract DeployPontifex is Script {
    address constant UNIFIED_BRIDGE = 0x2a3DD3EB832aF982ec71669E178424b10Dca2EDe;
    address constant L1_USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;

    function run() external {
        address issuer = vm.envAddress("ISSUER_ADDRESS");
        address custodiaFund = vm.envAddress("CUSTODIA_FUND");   // maintenance multisig
        address praemiaFund = vm.envAddress("PRAEMIA_FUND");     // ValidatorRegistry / DAIO treasury
        address underlying = vm.envOr("UNDERLYING_TOKEN", L1_USDC);

        vm.startBroadcast(vm.envUint("DEPLOYER_PRIVATE_KEY"));
        Pontifex pontifex = new Pontifex();
        vm.stopBroadcast();

        vm.startBroadcast(vm.envUint("ISSUER_PRIVATE_KEY"));
        address[] memory e = new address[](0);
        uint256[] memory eu = new uint256[](0);
        address ponsAddr = pontifex.consecrarePontem("Pons USDC", "pUSDC", eu, eu, e);
        address custodiaAddr = pontifex.consecrareCustodiam(ponsAddr, underlying, false);
        Aerarium aer = new Aerarium(issuer, custodiaFund, praemiaFund);
        Troll trollC = new Troll(issuer, address(aer));
        trollC.setFlatMinimum(1e12); // ~$0.003 anti-manipulation floor
        PontemAgglayer pAgg = new PontemAgglayer(UNIFIED_BRIDGE, ponsAddr, issuer);
        Pons(ponsAddr).setLimens(address(pAgg), 1_000_000e6, 1_000_000e6);
        Omnipons omni = new Omnipons(issuer);
        omni.setTroll(address(trollC));
        omni.registrarePontem(keccak256("AGGLAYER_V1"), address(pAgg), IOmnipons.SigillumTier.AGGLAYER);
        vm.stopBroadcast();

        console2.log("Pontifex:", address(pontifex));
        console2.log("Pons:", ponsAddr);
        console2.log("Custodia:", custodiaAddr);
        console2.log("Aerarium:", address(aer));
        console2.log("Troll:", address(trollC));
        console2.log("PontemAgglayer:", address(pAgg));
        console2.log("Omnipons:", address(omni));
    }
}
