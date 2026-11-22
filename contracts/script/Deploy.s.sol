// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {QDayReadinessBadge} from "../src/QDayReadinessBadge.sol";

/// @notice Deploy QDayReadinessBadge to QoreChain testnet `qorechain-diana` (EVM chain id 9800).
///
/// Prerequisites (EVM lane admits transactions only from a prepared account - see README):
///   1. deployer has a registered ML-DSA-87 key (with proof of possession)
///   2. deployer has an open EVM authorization window with EMPTY allowed_targets, native_only=false,
///      max_txs >= 1 and max_value covering the deploy fee
///
///   dry run:   forge script script/Deploy.s.sol --rpc-url qorechain_testnet
///   broadcast: forge script script/Deploy.s.sol --rpc-url qorechain_testnet --broadcast --private-key $PRIVATE_KEY
contract Deploy is Script {
    function run() external returns (QDayReadinessBadge badge) {
        require(block.chainid == 9800, "Deploy: testnet only (qorechain-diana, chain id 9800); precompiles are not active on mainnet");

        // Preflight: the PQC key-status precompile must answer with real data.
        (bool ok, bytes memory ret) = address(uint160(0xa02)).staticcall(
            abi.encodeWithSignature("pqcKeyStatus(address)", address(1))
        );
        require(ok && ret.length >= 160, "Deploy: pqcKeyStatus precompile (0x..0a02) is not active on this RPC");
        console2.log("pqcKeyStatus precompile active, chain id:", block.chainid);

        vm.startBroadcast();
        badge = new QDayReadinessBadge();
        vm.stopBroadcast();

        console2.log("QDayReadinessBadge deployed at:", address(badge));
        console2.log("Put it in app/.env as VITE_BADGE_ADDRESS and in deployments/diana.json");
    }
}
