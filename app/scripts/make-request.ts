/**
 * Build mint-request.json from the command line (no browser/QoreX needed):
 * runs the 100-point audit for PRIVATE_KEY's account, asks the deployed contract for the exact 202 bytes to sign.
 *   pnpm make-request
 */
import { writeFileSync } from "node:fs";
import { createPublicClient, http, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { evmToQor } from "../src/lib/bech32.ts";
import { fetchAuditInputs } from "../src/lib/audit/fetch.ts";
import { buildReport } from "../src/lib/audit/score.ts";
import { badgeAbi, buildAuditStruct, mintRequestJson, qorechainTestnet } from "../src/lib/contract.ts";
import { CHAIN_ID_NATIVE } from "../src/lib/config.ts";

const badge = (process.env.VITE_BADGE_ADDRESS ?? "").trim() as Hex;
if (!/^0x[0-9a-fA-F]{40}$/.test(badge)) throw new Error("Set VITE_BADGE_ADDRESS in app/.env");
const pk = process.env.PRIVATE_KEY?.trim();
if (!pk) throw new Error("Set PRIVATE_KEY in app/.env");

const evm = privateKeyToAccount(pk as Hex).address;
const native = evmToQor(evm); // unified account: same 20 bytes (as in the workshop's `pnpm window status`)
const { inputs, warnings } = await fetchAuditInputs(native);
const report = buildReport({ nativeAddress: native, evmAddress: evm, chainId: CHAIN_ID_NATIVE, inputs, warnings });

console.log(`account ${evm}  /  ${native}`);
for (const l of report.lines) console.log(`  ${l.label.padEnd(32)} ${String(l.points).padStart(2)} / ${l.max}`);
console.log(`  TOTAL ${report.total} / 100  ${report.tier}`);
for (const w of warnings) console.log(`  warning: ${w}`);

const audit = buildAuditStruct(report); // throws unless key binding is 35/35
const pub = createPublicClient({ chain: qorechainTestnet, transport: http() });
const message = await pub.readContract({ address: badge, abi: badgeAbi, functionName: "mintMessage", args: [evm, audit] });
const existing = await pub.readContract({ address: badge, abi: badgeAbi, functionName: "badgeOf", args: [evm] });
const reqJson = JSON.parse(mintRequestJson(badge, evm, audit, message));
reqJson.action = existing !== 0n ? "refresh" : "mint";
writeFileSync("mint-request.json", JSON.stringify(reqJson, null, 2));
console.log(`action: ${reqJson.action}`);
console.log(`\nwrote mint-request.json (message ${(message.length - 2) / 2} bytes, valid 15 minutes)`);
console.log("next: open a window (pnpm window:scoped in the workshop folder), then  pnpm sign-mint mint-request.json --send");
