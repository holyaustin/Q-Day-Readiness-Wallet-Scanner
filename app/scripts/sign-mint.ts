/**
 * Sign the badge mint message with the account's ML-DSA-87 key and (optionally) send mint().
 *
 *   pnpm sign-mint mint-request.json            # prints the signature (nothing is sent)
 *   pnpm sign-mint mint-request.json --send     # signs, then sends mint() from PRIVATE_KEY
 *
 * .env (same convention as QoreChain's workshop-2/01-qday-vault):
 *   PRIVATE_KEY=0x…                     EVM key; sends the tx and must be the minter in the request
 *   QORE_PQC_RECOVERY_CODE=QRC1-…       the code the account's ML-DSA-87 key was created from
 *   (or QORE_MNEMONIC=… instead of the recovery code)
 *
 * A web page must never hold the post-quantum key, and QoreX cannot yet sign arbitrary ML-DSA messages,
 * which is why this runs locally. THROWAWAY TESTNET ACCOUNT ONLY.
 */
import { readFileSync } from "node:fs";
import { createPublicClient, createWalletClient, http, parseAbi, toHex, BaseError, ContractFunctionRevertedError, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { deriveUnifiedAccount, unifiedAccountFromSeed, pqcSign, fetchPqcStatus } from "@qorechain/sdk";
import { badgeAbi, qorechainTestnet } from "../src/lib/contract.ts";
import { PQC_KEY_STATUS_PRECOMPILE, REST_URL } from "../src/lib/config.ts";

const file = process.argv[2];
const send = process.argv.includes("--send");
if (!file) throw new Error("usage: pnpm sign-mint <mint-request.json> [--send]");

function why(e: unknown): string {
  if (e instanceof BaseError) {
    const r = e.walk((x) => x instanceof ContractFunctionRevertedError);
    if (r instanceof ContractFunctionRevertedError) return r.data?.errorName ?? r.reason ?? r.shortMessage;
    return e.shortMessage;
  }
  return String(e);
}

async function guardianAccount() {
  const mnemonic = process.env.QORE_MNEMONIC?.trim();
  if (mnemonic) return deriveUnifiedAccount(mnemonic, 0);
  const key = process.env.PRIVATE_KEY?.trim();
  const recoveryCode = process.env.QORE_PQC_RECOVERY_CODE?.trim();
  if (!key || !recoveryCode) throw new Error("Set QORE_MNEMONIC, or PRIVATE_KEY and QORE_PQC_RECOVERY_CODE, in .env");
  return unifiedAccountFromSeed(Uint8Array.from(Buffer.from(key.slice(2), "hex")), { recoveryCode });
}

const pk = process.env.PRIVATE_KEY?.trim();
if (!pk) throw new Error("Set PRIVATE_KEY in .env (it sends the transaction and is the minter)");
const sender = privateKeyToAccount(pk as Hex);

const req = JSON.parse(readFileSync(file, "utf8"));
if (sender.address.toLowerCase() !== String(req.minter).toLowerCase()) {
  throw new Error(`PRIVATE_KEY is ${sender.address} but the request was prepared for ${req.minter}.`);
}
const message = Uint8Array.from(Buffer.from((req.message as string).slice(2), "hex"));
if (message.length !== 202) throw new Error(`expected a 202-byte mint message, got ${message.length}`);

const g = await guardianAccount();
const pub = createPublicClient({ chain: qorechainTestnet, transport: http() });

// 1. the account must have a registered ML-DSA-87 key (REST) and the contract must see the same one (precompile)
const st = await fetchPqcStatus({ rest: REST_URL, address: g.cosmos });
if (!st.registered) throw new Error(`${g.cosmos} has no ML-DSA-87 key on chain`);
const [registered, algo, onChainKey, proven] = (await pub.readContract({
  address: PQC_KEY_STATUS_PRECOMPILE,
  abi: parseAbi(["function pqcKeyStatus(address) view returns (bool, uint8, bytes, bool)"]),
  functionName: "pqcKeyStatus",
  args: [sender.address],
})) as [boolean, number, Hex, boolean];
if (!registered || !proven || algo !== 1) throw new Error("This EVM address has no registered, possession-proven ML-DSA-87 key on testnet.");
const derivedPub = (g.pqc as any).publicKey as Uint8Array | undefined;
if (derivedPub && onChainKey.toLowerCase() !== toHex(derivedPub).toLowerCase()) {
  throw new Error("The ML-DSA-87 key derived from your recovery code/mnemonic is NOT the key registered on chain for this address. Use the same QRC1 code you registered with.");
}
if (!derivedPub) console.error("note: SDK key object has no .publicKey; skipped the derived-vs-registered comparison");

// 2. sign
const signature = pqcSign(g.pqc.secretKey, message);
const sigHex = toHex(signature);
console.error(`account  ${sender.address}\nML-DSA-87 signature: ${signature.length} bytes`);

if (!send) {
  console.log(sigHex);
} else {
  const a = req.audit;
  const wallet = createWalletClient({ account: sender, chain: qorechainTestnet, transport: http() });
  try {
    const hash = await wallet.writeContract({
      address: req.badge as Hex,
      abi: badgeAbi,
      functionName: req.action === "refresh" ? "refresh" : "mint",
      args: [{ hybridHistory: a.hybridHistory, kemStatus: a.kemStatus, hygiene: a.hygiene, auditHash: a.auditHash, deadline: BigInt(a.deadline) }, sigHex],
      gas: 1_500_000n,
    });
    const r = await pub.waitForTransactionReceipt({ hash });
    console.log(`${r.status === "success" ? (req.action === "refresh" ? "REFRESHED" : "MINTED") : "REVERTED"}  tx ${hash}  gas ${r.gasUsed}`);
    console.log(`https://explore.qore.network/tx/${hash}`);
  } catch (e) {
    console.log(`REFUSED: ${why(e)}`);
    if (/window|authori[sz]|invalid parameters/i.test(why(e))) console.log("(no live EVM window: open one with `pnpm window:scoped` in the workshop folder, wait ~10 s, retry)");
    process.exitCode = 1;
  }
}
