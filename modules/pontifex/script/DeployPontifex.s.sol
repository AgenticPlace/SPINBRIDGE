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
///         The issuer signs, from a wallet forge is given. No private key is read from the environment:
///         forge script script/DeployPontifex.s.sol --rpc-url $ETHEREUM_RPC_URL --ledger --sender $ISSUER_ADDRESS --broadcast --verify
///         UNDERLYING_TOKEN must have 18 decimals, as a Pons has (USDC, at 6, is refused by the factory).
contract DeployPontifex is Script {
    address constant UNIFIED_BRIDGE = 0x2a3DD3EB832aF982ec71669E178424b10Dca2EDe;

    function run() external {
        address issuer = vm.envAddress("ISSUER_ADDRESS");
        address custodiaFund = vm.envAddress("CUSTODIA_FUND");   // maintenance multisig
        address praemiaFund = vm.envAddress("PRAEMIA_FUND");     // ValidatorRegistry / DAIO treasury
        address underlying = vm.envAddress("UNDERLYING_TOKEN");
        string memory name = vm.envOr("PONS_NAME", string("Pons"));
        string memory symbol = vm.envOr("PONS_SYMBOL", string("PONS"));
        require(msg.sender == issuer, "the issuer signs: --sender must be ISSUER_ADDRESS");

        vm.startBroadcast();
        Pontifex pontifex = new Pontifex();
        address[] memory e = new address[](0);
        uint256[] memory eu = new uint256[](0);
        address ponsAddr = pontifex.consecrarePontem(name, symbol, eu, eu, e);
        address custodiaAddr = pontifex.consecrareCustodiam(ponsAddr, underlying, false);
        Aerarium aer = new Aerarium(issuer, custodiaFund, praemiaFund);
        Troll trollC = new Troll(issuer, address(aer));
        trollC.setFlatMinimum(1e12); // ~$0.003 anti-manipulation floor
        PontemAgglayer pAgg = new PontemAgglayer(UNIFIED_BRIDGE, ponsAddr, issuer);
        Pons(ponsAddr).setLimens(address(pAgg), 1_000_000e18, 1_000_000e18);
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
