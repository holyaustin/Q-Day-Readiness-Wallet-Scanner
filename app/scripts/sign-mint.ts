/**
 * Sign the badge mint message with the account's ML-DSA-87 key and (optionally) send the mint tx.
 *   pnpm sign-mint mint-request.json            # prints the signature
 *   pnpm sign-mint mint-request.json --send     # signs + sends mint() with the EVM key of the same mnemonic
 *
 * Why a script: QoreX cannot (yet) sign arbitrary ML-DSA-87 messages nor send EVM transactions, and a web page
 * must never hold the post-quantum key. USE A THROWAWAY TESTNET MNEMONIC ONLY.
 */
import { readFileSync } from "node:fs";
import { createPublicClient, createWalletClient, http, parseAbi, toBytes, toHex, type Hex } from "viem";
import { mnemonicToAccount } from "viem/accounts";
import { mldsa } from "@qorechain/pqc";
import { addressFromPublicKey, deriveCanonicalPqKey, deriveClassicalKey } from "@qorechain/qoresign";
import { badgeAbi, qorechainTestnet } from "../src/lib/contract.ts";
import { PQC_KEY_STATUS_PRECOMPILE } from "../src/lib/config.ts";

const file = process.argv[2];
const send = process.argv.includes("--send");
const mnemonic = process.env.QORE_MNEMONIC?.trim();
if (!file || !mnemonic) throw new Error("usage: QORE_MNEMONIC='…' pnpm sign-mint <mint-request.json> [--send]");

const req = JSON.parse(readFileSync(file, "utf8"));
const message = req.message as Hex;

// 1. derive the keys
const classical = deriveClassicalKey({ mnemonic });
const nativeAddr = addressFromPublicKey(classical.publicKey, "secp256k1").bech32;
const pq: any = deriveCanonicalPqKey({ mnemonic, address: nativeAddr });
const secretKey = pq.secretKey ?? pq.privateKey;
if (!secretKey) throw new Error(`Unexpected QoreSign key shape (keys: ${Object.keys(pq)}). Check @qorechain/qoresign docs.`);
const evm = mnemonicToAccount(mnemonic);
console.error(`native ${nativeAddr}\nevm    ${evm.address}`);
if (evm.address.toLowerCase() !== String(req.minter).toLowerCase()) {
  throw new Error(`Mnemonic EVM address ${evm.address} != request minter ${req.minter}. Request was prepared for another account.`);
}

// 2. confirm this PQ key is the one registered on chain for the minter
const pub = createPublicClient({ chain: qorechainTestnet, transport: http() });
const [registered, algo, onChainKey, proven] = (await pub.readContract({
  address: PQC_KEY_STATUS_PRECOMPILE,
  abi: parseAbi(["function pqcKeyStatus(address) view returns (bool, uint8, bytes, bool)"]),
  functionName: "pqcKeyStatus",
  args: [evm.address],
})) as [boolean, number, Hex, boolean];
if (!registered || !proven || algo !== 1) throw new Error("This EVM account has no registered, possession-proven ML-DSA-87 key on testnet.");
if (onChainKey.toLowerCase() !== toHex(pq.publicKey).toLowerCase()) {
  throw new Error("The ML-DSA-87 key derived from this mnemonic is NOT the key registered on chain for this EVM address (QoreX derives the native and EVM lanes separately).");
}

// 3. sign + self-verify
const signature = mldsa.sign(secretKey, toBytes(message));
if (!mldsa.verify(pq.publicKey, toBytes(message), signature)) throw new Error("self-verification failed");
const sigHex = toHex(signature);
console.error(`ML-DSA-87 signature: ${signature.length} bytes (self-verified)`);

if (!send) {
  console.log(sigHex);
} else {
  const wallet = createWalletClient({ account: evm, chain: qorechainTestnet, transport: http() });
  const a = req.audit;
  const hash = await wallet.writeContract({
    address: req.badge as Hex,
    abi: badgeAbi,
    functionName: "mint",
    args: [{ hybridHistory: a.hybridHistory, kemStatus: a.kemStatus, hygiene: a.hygiene, auditHash: a.auditHash, deadline: BigInt(a.deadline) }, sigHex],
  });
  console.log(`mint tx: ${hash}\nexplorer: https://explore.qore.network/tx/${hash}`);
}
