import { useState } from "react";
import { createPublicClient, createWalletClient, custom, http, type Hex } from "viem";
import { connectQorex, type WalletSession } from "./lib/wallet.ts";
import { fetchAuditInputs, inspectHybridTx } from "./lib/audit/fetch.ts";
import { buildReport } from "./lib/audit/score.ts";
import type { AuditReport } from "./lib/audit/types.ts";
import { sendHybridProof } from "./lib/hybridProof.ts";
import { badgeAbi, buildAuditStruct, mintRequestJson, qorechainTestnet, type AuditStruct } from "./lib/contract.ts";
import { CHAIN_ID_NATIVE, EXPLORER_URL } from "./lib/config.ts";

const BADGE = (import.meta.env.VITE_BADGE_ADDRESS ?? "") as Hex;
const deployed = /^0x[0-9a-fA-F]{40}$/.test(BADGE) && !/^0x0+$/.test(BADGE);
const pub = createPublicClient({ chain: qorechainTestnet, transport: http() });
const err = (e: unknown) => (e instanceof Error ? e.message : String(e));

export function App() {
  const [wallet, setWallet] = useState<WalletSession | null>(null);
  const [report, setReport] = useState<AuditReport | null>(null);
  const [busy, setBusy] = useState("");
  const [msg, setMsg] = useState("");
  const [proof, setProof] = useState<string>("");
  const [audit, setAudit] = useState<AuditStruct | null>(null);
  const [request, setRequest] = useState("");
  const [sig, setSig] = useState("");
  const [txHash, setTxHash] = useState("");

  async function run<T>(label: string, fn: () => Promise<T>) {
    setBusy(label); setMsg("");
    try { return await fn(); } catch (e) { setMsg(err(e)); } finally { setBusy(""); }
  }

  const connect = () => run("connect", async () => setWallet(await connectQorex()));

  const scan = () => run("scan", async () => {
    if (!wallet?.nativeAddress) throw new Error("No native qor1… address from the wallet.");
    const { inputs, warnings } = await fetchAuditInputs(wallet.nativeAddress);
    setReport(buildReport({ nativeAddress: wallet.nativeAddress, evmAddress: wallet.evmAddress, chainId: CHAIN_ID_NATIVE, inputs, warnings: [...wallet.notes, ...warnings] }));
  });

  const hybrid = () => run("hybrid", async () => {
    const r = await sendHybridProof(wallet!.nativeAddress!);
    const check = await inspectHybridTx(r.txHash).catch((e) => ({ error: err(e) }));
    setProof(JSON.stringify({ ...r, onChainCheck: check }, null, 2));
  });

  const prepare = () => run("prepare", async () => {
    if (!deployed) throw new Error("Set VITE_BADGE_ADDRESS in app/.env to the deployed contract address.");
    const a = buildAuditStruct(report!);
    const message = await pub.readContract({ address: BADGE, abi: badgeAbi, functionName: "mintMessage", args: [wallet!.evmAddress as Hex, a] });
    setAudit(a);
    setRequest(mintRequestJson(BADGE, wallet!.evmAddress as Hex, a, message));
  });

  const submit = () => run("mint", async () => {
    const provider = wallet?.evmProvider;
    if (!provider || !audit) throw new Error("Prepare a mint request first.");
    const wc = createWalletClient({ account: wallet!.evmAddress as Hex, chain: qorechainTestnet, transport: custom(provider as any) });
    setTxHash(await wc.writeContract({ address: BADGE, abi: badgeAbi, functionName: "mint", args: [audit, sig.trim() as Hex] }));
  });

  return (
    <main>
      <h1>Q-Day Readiness Wallet Scanner</h1>
      <div className="sub">Audit your QoreChain account against post-quantum criteria, then mint a soulbound badge. Testnet <code>qorechain-diana</code> (9800).</div>

      <section className="card"><h2>1 · Connect QoreX</h2>
        <button onClick={connect} disabled={!!busy}>{wallet ? "Reconnect" : "Connect QoreX"}</button>
        {wallet && <div className="row" style={{ flexDirection: "column", alignItems: "start" }}>
          <div>Native: <code>{wallet.nativeAddress ?? "—"}</code></div>
          <div>EVM: <code>{wallet.evmAddress ?? "—"}</code></div>
          <div className={wallet.unified ? "ok" : "warn"}>{wallet.unified ? "Same identity on both lanes" : "Lanes are not confirmed to be the same identity"}</div>
        </div>}
      </section>

      <section className="card"><h2>2 · 100-point PQC audit</h2>
        <button onClick={scan} disabled={!wallet || !!busy}>{busy === "scan" ? "Scanning…" : "Run audit"}</button>
        {report && <>
          <div className="row"><span className="score">{report.total}</span><span>/ 100 · <b>{report.tier}</b></span></div>
          {report.lines.map((l) => <div className="line" key={l.id}>
            <div className="row" style={{ justifyContent: "space-between", margin: 0 }}><b>{l.label}</b><span>{l.points} / {l.max}</span></div>
            <div className="bar"><i style={{ width: `${(l.points / l.max) * 100}%` }} /></div>
            <ul>{l.notes.map((n, i) => <li key={i}>{n}</li>)}</ul></div>)}
          {report.warnings.map((w, i) => <div className="warn" key={i}>⚠ {w}</div>)}
        </>}
      </section>

      <section className="card"><h2>3 · Hybrid-signed proof transaction (secp256k1 + ML-DSA-87)</h2>
        <div className="mute">QoreX signs with both keys inside the wallet. Sends 1 uqor to yourself on the native lane.</div>
        <div className="row"><button onClick={hybrid} disabled={!wallet?.nativeAddress || !!busy}>{busy === "hybrid" ? "Waiting for QoreX…" : "Send hybrid proof tx"}</button></div>
        {proof && <pre>{proof}</pre>}
        <div className="mute">Verify independently: <code>npx -y @qorechain/qore-cli pq status &lt;txHash&gt;</code> → expect tier <code>pqc</code>, <code>verified: true</code>.</div>
      </section>

      <section className="card"><h2>4 · Mint the soulbound badge</h2>
        {!deployed && <div className="warn">VITE_BADGE_ADDRESS is not set. Deploy the contract first (README).</div>}
        {report && !report.mintable && <div className="bad">Key binding is {report.lines[0].points}/35. The contract only mints for a registered, possession-proven ML-DSA-87 key.</div>}
        <div className="row"><button onClick={prepare} disabled={!report?.mintable || !wallet?.evmAddress || !!busy}>Prepare mint request</button></div>
        {request && <>
          <div className="mute">The ML-DSA-87 signature must come from your post-quantum key. QoreX cannot sign arbitrary messages yet, so run this locally with your throwaway testnet account:</div>
          <pre>{`cd app   # .env: PRIVATE_KEY + QORE_PQC_RECOVERY_CODE (or QORE_MNEMONIC) + VITE_BADGE_ADDRESS\npnpm sign-mint mint-request.json --send`}</pre>
          <div className="row"><button className="ghost" onClick={() => { const a = document.createElement("a"); a.href = URL.createObjectURL(new Blob([request], { type: "application/json" })); a.download = "mint-request.json"; a.click(); }}>Download mint-request.json</button></div>
          <div className="mute">Or paste the signature printed by <code>pnpm sign-mint</code> (without <code>--send</code>) and submit from a wallet that can send EVM transactions:</div>
          <textarea rows={3} placeholder="0x… (4627-byte ML-DSA-87 signature)" value={sig} onChange={(e) => setSig(e.target.value)} />
          <div className="row"><button onClick={submit} disabled={!sig || !!busy}>Submit mint</button></div>
        </>}
        {txHash && <div>Mint tx: <a href={`${EXPLORER_URL}/tx/${txHash}`} target="_blank" rel="noreferrer">{txHash}</a></div>}
      </section>
      {msg && <div className="card bad">{msg}</div>}
    </main>
  );
}
