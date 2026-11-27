/**
 * Live checks against the REAL QoreChain testnet node (no mocks, no local EVM).
 * Why not Foundry fork tests: `forge --fork-url` runs the EVM locally and only copies state, so QoreChain's native
 * precompiles (0x…0a01 / 0x…0a02) do not exist there. eth_call goes to the node, which does have them.
 *
 *   pnpm live-check                                   # precompile checks only
 *   BADGE=0x… pnpm live-check                         # + contract checks against the deployed badge
 *   BADGE=0x… REGISTERED=0x… pnpm live-check          # + registered-account check (real key read + real verify)
 */
import { createPublicClient, decodeAbiParameters, encodeFunctionData, http, parseAbi, type Hex } from "viem";
import { badgeAbi, qorechainTestnet } from "../src/lib/contract.ts";
import { PQC_KEY_STATUS_PRECOMPILE } from "../src/lib/config.ts";

const VERIFY = "0x0000000000000000000000000000000000000a01" as const;
const BADGE = process.env.BADGE as Hex | undefined;
const REGISTERED = process.env.REGISTERED as Hex | undefined;
const pub = createPublicClient({ chain: qorechainTestnet, transport: http(process.env.EVM_RPC) });
const zeros = (n: number) => ("0x" + "00".repeat(n)) as Hex;

let failed = 0;
async function check(name: string, fn: () => Promise<string | void>) {
  try {
    const note = await fn();
    console.log(`PASS  ${name}${note ? "  — " + note : ""}`);
  } catch (e) {
    failed++;
    console.log(`FAIL  ${name}\n      ${(e as Error).message.split("\n")[0]}`);
  }
}
function skip(name: string, why: string) { console.log(`SKIP  ${name}  — ${why}`); }

async function revertName(fn: () => Promise<unknown>): Promise<string> {
  try { await fn(); return "(no revert)"; }
  catch (e: any) { return e?.cause?.data?.errorName ?? e?.data?.errorName ?? e?.walk?.()?.data?.errorName ?? String(e?.shortMessage ?? e); }
}

await check("chain id is 9800", async () => {
  const id = await pub.getChainId();
  if (id !== 9800) throw new Error(`got ${id}`);
});

await check("pqcKeyStatus precompile answers for an unregistered account", async () => {
  const data = encodeFunctionData({ abi: parseAbi(["function pqcKeyStatus(address) view returns (bool,uint8,bytes,bool)"]), functionName: "pqcKeyStatus", args: ["0x0000000000000000000000000000000000000001"] });
  const { data: ret } = await pub.call({ to: PQC_KEY_STATUS_PRECOMPILE, data });
  if (!ret || ret.length < 2 + 160 * 2) throw new Error(`short/empty return (${ret?.length ?? 0} chars): precompile inactive on this RPC`);
  const [registered, algo, key, proven] = decodeAbiParameters([{ type: "bool" }, { type: "uint8" }, { type: "bytes" }, { type: "bool" }], ret);
  if (registered || algo !== 0 || key !== "0x" || proven) throw new Error("expected (false,0,0x,false)");
});

await check("pqcVerify precompile rejects a zero signature (returns false, not empty)", async () => {
  const data = encodeFunctionData({ abi: parseAbi(["function pqcVerify(bytes,bytes,bytes) view returns (bool)"]), functionName: "pqcVerify", args: [zeros(2592), zeros(4627), "0x1234"] });
  const { data: ret } = await pub.call({ to: VERIFY, data });
  if (!ret || ret.length !== 2 + 64) throw new Error(`expected 32 bytes, got ${ret ? (ret.length - 2) / 2 : 0}: precompile inactive`);
  if (BigInt(ret) !== 0n) throw new Error("verifier returned true for a zero signature");
});

if (!BADGE) {
  skip("contract checks", "set BADGE=0x… (deployed address)");
} else {
  const audit = { hybridHistory: 10, kemStatus: 10, hygiene: 10, auditHash: zeros(32), deadline: BigInt(Math.floor(Date.now() / 1000) + 900) };

  await check("deployed contract has the expected constants", async () => {
    const tag = await pub.readContract({ address: BADGE, abi: parseAbi(["function MESSAGE_TAG() view returns (string)"]), functionName: "MESSAGE_TAG" });
    if (tag !== "QDAY-READINESS-BADGE-v1") throw new Error(`tag ${tag}`);
  });

  await check("unregistered account is refused by the real key registry (KeyNotRegistered)", async () => {
    const name = await revertName(() => pub.simulateContract({ address: BADGE, abi: badgeAbi, functionName: "mint", args: [audit, zeros(4627)], account: "0x000000000000000000000000000000000000dEaD" }));
    if (name !== "KeyNotRegistered") throw new Error(`got ${name}`);
  });

  if (!REGISTERED) {
    skip("registered-account check", "set REGISTERED=0x… (EVM address with a registered, proven ML-DSA-87 key)");
  } else {
    await check("registered account: contract reads the real key; message is 202 bytes", async () => {
      const msg = await pub.readContract({ address: BADGE, abi: badgeAbi, functionName: "mintMessage", args: [REGISTERED, audit] });
      if ((msg.length - 2) / 2 !== 202) throw new Error(`message length ${(msg.length - 2) / 2}`);
    });
    await check("registered account + wrong signature is rejected by the REAL verifier (BadPqcSignature)", async () => {
      const name = await revertName(() => pub.simulateContract({ address: BADGE, abi: badgeAbi, functionName: "mint", args: [audit, zeros(4627)], account: REGISTERED }));
      if (name !== "BadPqcSignature") throw new Error(`got ${name}`);
    });
  }
}

console.log(failed ? `\n${failed} check(s) failed` : "\nall live checks passed");
process.exit(failed ? 1 : 0);
