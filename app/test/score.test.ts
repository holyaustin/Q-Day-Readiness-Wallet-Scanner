import test from "node:test";
import assert from "node:assert/strict";
import { buildReport, scoreKeyBinding, scoreHybridHistory, scoreKem, scoreHygiene, tierFor, canonicalJson, attestedComponents } from "../src/lib/audit/score.ts";
import { parsePqcAccount, parseKem, parseEvmWindow, parseBalanceUqor, summarizeTxs } from "../src/lib/audit/parse.ts";
import type { AuditInputs } from "../src/lib/audit/types.ts";

const base: AuditInputs = {
  pqcAccount: { found: false, algorithmId: null, algorithmName: null, keyType: null, possessionProven: null },
  kem: { found: false },
  evmWindow: { found: false, live: false, nativeOnly: false, allowedTargets: [] },
  txs: { total: 0, hybrid: 0, enrollment: 0 },
  balanceUqor: 0n,
};
const withKey = (proven: boolean | null): AuditInputs => ({
  ...base,
  pqcAccount: { found: true, algorithmId: 1, algorithmName: "dilithium5", keyType: "hybrid", possessionProven: proven },
});

test("empty account scores 6/100 (inactive window earns the 6 hygiene points)", () => {
  const r = buildReport({ nativeAddress: "qor1x", evmAddress: null, chainId: "qorechain-diana", inputs: base });
  assert.equal(r.total, 6);
  assert.equal(r.tier, "Q-VULNERABLE");
  assert.equal(r.mintable, false);
});

test("key binding: 0 / 5 / 25 / 35", () => {
  assert.equal(scoreKeyBinding(base).points, 0);
  assert.equal(scoreKeyBinding({ ...base, pqcAccount: { ...withKey(true).pqcAccount, algorithmId: 2, algorithmName: "other" } }).points, 5);
  assert.equal(scoreKeyBinding(withKey(false)).points, 25);
  assert.equal(scoreKeyBinding(withKey(null)).points, 25);
  assert.equal(scoreKeyBinding(withKey(true)).points, 35);
});

test("hybrid history scales with the hybrid share", () => {
  const h = (hybrid: number, total: number) => scoreHybridHistory({ ...base, txs: { total, hybrid, enrollment: 0 } }).points;
  assert.equal(h(0, 0), 0);
  assert.equal(h(0, 4), 0);
  assert.equal(h(2, 4), 15);
  assert.equal(h(4, 4), 30);
  assert.equal(h(1, 3), 10);
});

test("kem is all-or-nothing 20", () => {
  assert.equal(scoreKem(base).points, 0);
  assert.equal(scoreKem({ ...base, kem: { found: true } }).points, 20);
});

test("hygiene components add up to 15 and a wide-open window costs 4", () => {
  const good: AuditInputs = { ...base, balanceUqor: 1n, txs: { total: 5, hybrid: 5, enrollment: 0 } };
  assert.equal(scoreHygiene(good).points, 15);
  const open = { ...good, evmWindow: { found: true, live: true, nativeOnly: false, allowedTargets: [] } };
  assert.equal(scoreHygiene(open).points, 11);
  const scoped = { ...good, evmWindow: { found: true, live: true, nativeOnly: true, allowedTargets: [] } };
  assert.equal(scoreHygiene(scoped).points, 15);
  const targeted = { ...good, evmWindow: { found: true, live: true, nativeOnly: false, allowedTargets: ["0xabc"] } };
  assert.equal(scoreHygiene(targeted).points, 15);
});

test("a fully ready account scores exactly 100 and is mintable", () => {
  const full: AuditInputs = { ...withKey(true), kem: { found: true }, balanceUqor: 10n, txs: { total: 6, hybrid: 6, enrollment: 1 } };
  const r = buildReport({ nativeAddress: "qor1x", evmAddress: "0x1", chainId: "qorechain-diana", inputs: full });
  assert.equal(r.total, 100);
  assert.equal(r.tier, "Q-READY");
  assert.equal(r.mintable, true);
  assert.deepEqual(attestedComponents(r), { hybridHistory: 30, kemStatus: 20, hygiene: 15 });
});

test("component maxima match the contract (35/30/20/15 = 100)", () => {
  const full: AuditInputs = { ...withKey(true), kem: { found: true }, balanceUqor: 1n, txs: { total: 9, hybrid: 9, enrollment: 0 } };
  const r = buildReport({ nativeAddress: "a", evmAddress: null, chainId: "c", inputs: full });
  assert.deepEqual(r.lines.map((l) => l.max), [35, 30, 20, 15]);
  for (const l of r.lines) assert.ok(l.points <= l.max);
});

test("tier boundaries match QDayReadinessBadge._tier", () => {
  assert.equal(tierFor(100), "Q-READY");
  assert.equal(tierFor(90), "Q-READY");
  assert.equal(tierFor(89), "Q-AWARE");
  assert.equal(tierFor(70), "Q-AWARE");
  assert.equal(tierFor(69), "Q-EXPOSED");
  assert.equal(tierFor(40), "Q-EXPOSED");
  assert.equal(tierFor(39), "Q-VULNERABLE");
});

test("canonicalJson is key-order independent", () => {
  assert.equal(canonicalJson({ b: 1, a: [2, { d: 1, c: 2 }] }), canonicalJson({ a: [2, { c: 2, d: 1 }], b: 1 }));
  assert.equal(canonicalJson({ a: 1 }), '{"a":1}');
});

// ---- parsers, with response shapes copied from https://docs.qorechain.io/api-reference/rest-grpc-endpoints
test("parsePqcAccount handles found / not found / missing possession_proven", () => {
  assert.equal(parsePqcAccount({ found: false, account: null }).found, false);
  const rec = parsePqcAccount({ found: true, account: { algorithm_id: 1, algorithm_name: "dilithium5", key_type: "hybrid", possession_proven: false } });
  assert.deepEqual(rec, { found: true, algorithmId: 1, algorithmName: "dilithium5", keyType: "hybrid", possessionProven: false });
  assert.equal(parsePqcAccount({ found: true, account: { algorithm_id: "1" } }).algorithmId, 1);
  assert.equal(parsePqcAccount({ found: true, account: { algorithm_id: 1 } }).possessionProven, null);
});

test("parseKem / parseEvmWindow / parseBalanceUqor", () => {
  assert.equal(parseKem({ found: false, key: null }).found, false);
  assert.equal(parseKem({ found: true, key: {} }).found, true);
  const w = parseEvmWindow({ found: true, live: true, native_only: false, allowed_targets: [] });
  assert.deepEqual(w, { found: true, live: true, nativeOnly: false, allowedTargets: [] });
  assert.equal(parseBalanceUqor({ balances: [{ denom: "uqor", amount: "1234567" }] }), 1234567n);
  assert.equal(parseBalanceUqor({ balances: [] }), 0n);
  assert.equal(parseBalanceUqor(null), 0n);
});

test("summarizeTxs counts hybrid layers and skips key enrollment", () => {
  const send = (ext: boolean) => ({ body: { messages: [{ "@type": "/cosmos.bank.v1beta1.MsgSend" }], extension_options: ext ? [{ "@type": "/qorechain.pqc.v1.PQCHybridSignature" }] : [] } });
  const reg = { body: { messages: [{ "@type": "/qorechain.pqc.v1.MsgRegisterPQCKeyV2" }], extension_options: [] } };
  assert.deepEqual(summarizeTxs({ txs: [send(true), send(true), send(false), reg] }), { total: 3, hybrid: 2, enrollment: 1 });
  assert.deepEqual(summarizeTxs({}), { total: 0, hybrid: 0, enrollment: 0 });
});
