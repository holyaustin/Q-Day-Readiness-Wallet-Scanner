# Q-Day Readiness Wallet Scanner

Audit a QoreChain account against four post-quantum criteria (100 points) and mint a **soulbound ERC-721 badge**
(`QDayReadinessBadge`) on testnet `qorechain-diana` (EVM chain id **9800**). Built for *Build Before Q-Day* (Quantum Pass).

| Criterion | Pts | Source |
|---|---|---|
| ML-DSA-87 key binding | 35 | REST `/qorechain/pqc/v1/account/{addr}`; **re-verified on-chain at mint** via the `pqcKeyStatus` precompile |
| Hybrid signature history | 30 | share of the account's native-lane txs carrying `PQCHybridSignature` |
| ML-KEM-1024 encryption status | 20 | REST `/qorechain/pqc/v1/kem/{addr}` |
| Testnet activity & hygiene | 15 | funded 3, active 3, 5+ txs 3, EVM window not wide-open 6 |

The rubric is this project's own (QoreChain publishes none); see `app/src/lib/audit/score.ts`.

## Important design facts (from the QoreChain docs)
1. **EVM transactions are never hybrid-signed** (`qore pq status` reports `tier: classical, reason: evm_lane`). So the mint
   requires an **ML-DSA-87 signature inside the call**, verified on-chain by the `pqcVerify` precompile (`0x…0a01`),
   over a message that binds chain id, contract, minter, nonce, scores and key hash. secp256k1 (EVM tx) + ML-DSA-87
   (verified in-contract) must both authorise the mint.
2. **QoreX today** cannot send EVM transactions or sign arbitrary ML-DSA messages, and a web page must not hold the PQ key.
   So the app does connect + audit + the hybrid proof tx; the ML-DSA signature and mint are done by `app/scripts/sign-mint.ts`
   with a **throwaway testnet mnemonic** (same pattern as QoreChain's workshop).
3. QoreX derives its native (`m/44'/118'`) and EVM (`m/44'/60'`) addresses separately; they are **different identities**
   (checked: the docs' mock pair does not convert into each other). The app warns; the mint needs the EVM account that
   holds the registered key.
4. The three non-key components are **attested** by the minter (hash stored as `auditHash`); only key binding is proven on-chain.
5. Precompiles are **testnet only**; on mainnet `mint()` fails closed (`PrecompileInactive`).

> Full deploy + test walkthrough with E2E test cases: **docs/DEPLOY_AND_TEST.md**

## Layout
```
contracts/   Foundry: src/QDayReadinessBadge.sol, test/ (unit + fuzz), script/Deploy.s.sol
app/         Vite + React + viem: src/lib (bech32, audit, contract, wallet), scripts/sign-mint.ts, test/
docs/        (put your hybrid-tx evidence here)
```

## Setup
```bash
./setup.sh        # forge install forge-std + OpenZeppelin v5.1.0, forge build/test, app install
```

## Tests
```bash
cd contracts
forge test                                   # 36 unit + fuzz tests, offline 
cd ../app && pnpm live-check     # REAL precompiles via eth_call (forge fork cannot reach them)
pnpm test                         # scoring / bech32 tests (Node 22, no install needed)
```
**What is real vs. stand-in:** the badge contract, OpenZeppelin ERC-721, soulbound rules, nonces, deadlines and tokenURI
run for real in every test. A local EVM has no QoreChain precompiles, so the unit tests etch two *stand-ins* at `0x…0a01/0a02`
(`test/utils/PqcStandIns.sol`; the same technique QoreChain's own workshop uses). `pnpm live-check` calls the **genuine** testnet precompiles over `eth_call` with no mocking
(Foundry forks cannot, because QoreChain precompiles run only inside the node).

## Deploy (testnet)
Prereqs for any EVM tx on QoreChain: funded account ([faucet](https://dashboard.qorechain.io/faucet)), registered ML-DSA-87 key
(with proof of possession), and an open **EVM authorisation window** (empty `allowed_targets`, `native_only=false`) opened from
the native lane — see https://docs.qorechain.io/build-before-qday/workshop-2 (`pnpm window register`, `pnpm window:scoped`).
```bash
cd contracts
forge script script/Deploy.s.sol --rpc-url qorechain_testnet                        # dry run
forge script script/Deploy.s.sol --rpc-url qorechain_testnet --broadcast --private-key $PRIVATE_KEY
```
Record the address in `contracts/deployments/diana.json` and `app/.env` (`VITE_BADGE_ADDRESS`).

## Run the app and mint
```bash
cd app && cp .env.example .env && pnpm dev
```
1. Connect QoreX → 2. Run audit → 3. *Send hybrid proof tx* (QoreX signs with both keys), then verify:
   `npx -y @qorechain/qore-cli pq status <txHash>` → `tier: pqc`, `verified: true`. Save evidence in `docs/`.
4. *Prepare mint request* → download `mint-request.json` → `QORE_MNEMONIC='…' pnpm sign-mint mint-request.json --send`.

## Quantum Pass checklist
| Requirement | Status |
|---|---|
| Scaffold with `create-qorechain-dapp@0.14.0` | **TODO (you):** this repo was hand-built offline. Run `npx create-qorechain-dapp@0.14.0 x` and, if the rules require it, port `app/src` into it. |
| QoreX on chain 9800 | Implemented (`wallet.ts`, EIP-6963 `network.qore.qorex` + native lane) — untested against a real wallet |
| Forge-deployed Solidity contract using `qorechain-asset-kit` | Contract + forge deploy done. **Gap:** the contract does not import the Asset Kit (kit is v0.1.0 and targets regulated tokens). It re-implements the kit's strict `pqcKeyStatus` decoding. If imports are mandatory, `forge install qorechain/qorechain-asset-kit@v0.1.0` and gate `mint` with its `QoreChainHybridHolderGuard.isHybridHolder`. |
| Hybrid-signed tx executed and verified | Button + verification implemented; **you must run it** and keep the tx hash |

## Honest status
Not compiled or executed by the author (AI sandbox had no network/Foundry). Verified: TypeScript scoring/bech32 tests (16 pass).
Unverified: `forge build/test`, `pnpm build`, the shape of `deriveCanonicalPqKey` output, `message.sender` tx search on this chain,
QoreX native-lane calls. Expect small fixes. Also run the Contract Auditor on the dashboard before relying on anything.

## Attributions
Apache-2.0 / MIT components used as dependencies, unmodified: `@qorechain/qorex-types`, `@qorechain/qoresign`, `@qorechain/pqc`
(QoreChain Association, Apache-2.0); `IQorePQC.sol` interface copied from QoreChain docs; OpenZeppelin Contracts v5 (MIT);
forge-std (MIT/Apache-2.0); viem (MIT); cosmjs-types (Apache-2.0); React (MIT); Vite (MIT).

License: MIT (`LICENSE`).
