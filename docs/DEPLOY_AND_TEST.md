# Deploy & Test Guide

Network: `qorechain-diana` testnet · EVM chain id **9800** · EVM RPC `https://evm-testnet.qore.host` · REST `https://api-testnet.qore.host` · explorer `https://explore.qore.network`.

> Use **throwaway testnet accounts only**. Never put a mainnet or real-funds mnemonic/private key in `.env`, shell history or a script.

---------------------------------------------------------------------
## 0. Prerequisites

| Tool | Check | Install |
|---|---|---|
| Node ≥ 22 | `node -v` | nodejs.org |
| pnpm | `pnpm -v` | `npm i -g pnpm` |
| Foundry | `forge --version && cast --version` | getfoundry.sh → `foundryup` |
| git | `git --version` | |
| QoreX wallet (extension) | installed, testnet selected | see https://docs.qorechain.io/qorex/browser-extension |

```bash
export RPC=https://evm-testnet.qore.host
export REST=https://api-testnet.qore.host
curl -s $REST/cosmos/evm/vm/v1/params | jq .params.active_static_precompiles   # must list ...0a01 and ...0a02
```
If `0a01`/`0a02` are missing, the testnet governance list changed: mint will fail closed (`PrecompileInactive`).

---------------------------------------------------------------------
## 1. Build and test the contract

```bash
./setup.sh                 # forge install forge-std + OpenZeppelin v5.1.0, forge build, forge test, app install
cd contracts
```

### 1A. Offline unit + fuzz tests (no network)
```bash
forge test -vv
```
Expected: all `QDayReadinessBadgeTest` tests pass (36 incl. 2 fuzz). 
Only the two precompiles are stand-ins here (`test/utils/PqcStandIns.sol`).

| Area | Test names (prefix `test_` / `testFuzz_`) |
|---|---|
| Happy path | `mint_recordsScoreAndBindsKey`, `minimumScoreIs35`, `maximumScoreIs100`, `mintMessage_hasDocumentedLength` (202 bytes) |
| Key gating | `mint_revertsWhenKeyNotRegistered`, `…KeyIsNotMlDsa87`, `…PossessionNotProven`, `mintMessage_revertsForUnregisteredAccount` |
| Signature binding | different scores, wrong key, other minter, other contract, other chain id, expired, exactly-at-deadline |
| Ranges | each component above max; `scoreIsAlwaysSumOfComponents`, `rejectsAnyHybridHistoryAboveMax` |
| Lifecycle | already-has-badge, refresh (+replay rejected), burn then re-mint (nonce persists) |
| Soulbound / ERC-5192 | transfer, safeTransfer, approve, setApprovalForAll all revert; `locked`, interface ids, `Locked` event |
| tokenURI | on-chain base64 JSON |
| Fail closed | key-status and verify precompiles inactive → `PrecompileInactive` |

Useful: `forge test --match-test mint_revertsWhenExpired -vvvv` (trace), `forge test --gas-report`, `forge coverage`.

### 1B. Live checks against the REAL precompiles (no mocks)
**Foundry fork tests cannot do this.** `forge --fork-url` executes the EVM locally and only copies remote state, so QoreChain's native
precompiles (`0x…0a01`, `0x…0a02`) do not exist there (calls return empty data). An `eth_call` goes to the node, which has them.
So the real-precompile checks are in `app/scripts/live-check.ts`:
```bash
cd app
pnpm live-check                                        # precompile checks only (before deploy)
BADGE=0xDeployed pnpm live-check                       # + deployed-contract checks
BADGE=0xDeployed REGISTERED=0xYourEvmAddr pnpm live-check
```
| Check | Proves |
|---|---|
| chain id is 9800 | right network |
| `pqcKeyStatus` answers `(false,0,0x,false)` for `0x…01` | real key registry precompile is active |
| `pqcVerify` returns `false` for a zero signature | real ML-DSA-87 verifier is active and rejects garbage |
| (BADGE) `MESSAGE_TAG` | contract deployed as expected |
| (BADGE) unregistered account → `KeyNotRegistered` | contract + real registry gate minting |
| (REGISTERED) `mintMessage` is 202 bytes | contract reads the genuine key |
| (REGISTERED) wrong signature → `BadPqcSignature` | real verifier rejects a bad signature through the contract |

If the first two fail with "short/empty return", the testnet RPC does not serve the precompiles (check section 0's `curl`).

---------------------------------------------------------------------
## 2. Prepare the deployer / minter account

Any EVM transaction on QoreChain needs (1) funds, (2) a registered ML-DSA-87 key **with proof of possession**, (3) an open **EVM authorisation window** with *empty* `allowed_targets`, `native_only=false`, `max_txs ≥ 2` (deploy + mint) and `max_value` covering fees. Windows last ≤ 17,280 blocks.

**Route used in practice (C): private key + recovery code.** Create the account with `cast wallet new`, make a `QRC1-…` code with `pnpm window recovery-code` in the workshop folder, register with `pnpm window register`, open a window with `pnpm window:scoped`. Put the same `PRIVATE_KEY` and `QORE_PQC_RECOVERY_CODE` in `app/.env`; `pnpm make-request` then `pnpm sign-mint mint-request.json --send` mint without a browser wallet.

**⚠ Key-derivation consistency (biggest risk).** `app/scripts/sign-mint.ts` derives the ML-DSA-87 key from a **BIP-39 mnemonic** (QoreSign `deriveCanonicalPqKey`) and the EVM key from the same mnemonic (`m/44'/60'/0'/0/0`). The key registered on chain **must be that same key**, and the account that sends the tx must be the account that holds it. QoreChain's workshop tool derives its PQ key from a `QRC1-…` recovery code instead — a different key. Use one route consistently:

* **Route A (recommended): QoreSign.** Take a fresh mnemonic, register its canonical ML-DSA-87 key with `MsgRegisterPQCKeyV2` (QoreSign repo `examples/register-and-send`; https://github.com/qorechain/qoresign), then open a window with the SDK `openEvmWindow`. Then `sign-mint` works as written.
* **Route B: workshop tooling** (https://github.com/qorechain/build-before-qday → `workshop-2/01-qday-vault`): `cast wallet new` → `pnpm window recovery-code` → `pnpm window register` → `pnpm window:scoped` (needs 2+ txs for our flow; edit its budget if needed). Deploy with this account. For the **signature step**, you must sign `message` with the key derived from the recovery code using that repo's code instead of `sign-mint.ts`.
* QoreX-created accounts: QoreX registers a key for its **native** address; its **EVM** address is a different identity (verified against the docs' example pair), so `pqcKeyStatus(evmAddress)` will usually say *not registered*. Use QoreX for the audit and the hybrid proof tx (sections 5, tests E2E-02…05), not as the minter, unless your QoreX account is unified.

Fund via https://dashboard.qorechain.io/faucet (sign-in required) using the `qor1…` form.

### Verify the account is ready (all must pass before deploying)
```bash
EVM=0xYourEvmAddress ; QOR=qor1YourNativeAddress
curl -s $REST/qorechain/pqc/v1/account/$QOR | jq '.found, .account.algorithm_name, .account.possession_proven'
#   true  "dilithium5"  true
cast call 0x0000000000000000000000000000000000000a02 "pqcKeyStatus(address)(bool,uint8,bytes,bool)" $EVM --rpc-url $RPC
#   true  1  0x<2592 bytes>  true      <- this is exactly what the contract will see
curl -s $REST/qorechain/pqc/v1/evm_window/$QOR | jq '{live,remaining_txs,remaining_blocks,native_only,allowed_targets}'
#   live true, remaining_txs >= 2, native_only false, allowed_targets []
cast balance $EVM --rpc-url $RPC --ether
```
If the `pqcKeyStatus` call returns `false` for your EVM address but REST finds the key for `qor1…`, the identities differ (see ⚠ above).

---------------------------------------------------------------------
## 3. Deploy

```bash
cd contracts
export PRIVATE_KEY=0x...            # throwaway testnet EVM key of the prepared account
forge script script/Deploy.s.sol --rpc-url qorechain_testnet --sender $EVM            # 1. dry run
forge script script/Deploy.s.sol --rpc-url qorechain_testnet --broadcast --private-key $PRIVATE_KEY   # 2. real
```
Dry run must print `pqcKeyStatus precompile active, chain id: 9800`. If it says *Missing or invalid parameters* on broadcast, the window is closed/used up: re-open it, wait ~10 s (opening consumes a nonce), retry. The script refuses any chain other than 9800.

Record the result:
```bash
export BADGE=0xDeployedAddress
echo "VITE_BADGE_ADDRESS=$BADGE" >> ../app/.env
# also fill contracts/deployments/diana.json (address, deploy tx hash)
```

### 3A. Post-deploy smoke checks (read-only, no window needed)
```bash
cast code $BADGE --rpc-url $RPC | head -c 20                                  # non-empty
cast call $BADGE "MESSAGE_TAG()(string)" --rpc-url $RPC                       # "QDAY-READINESS-BADGE-v1"
cast call $BADGE "PQC_KEY_STATUS()(address)" --rpc-url $RPC                   # 0x…0a02
cast call $BADGE "MAX_KEY_BINDING()(uint8)" --rpc-url $RPC                    # 35
cast call $BADGE "name()(string)" --rpc-url $RPC                              # Q-Day Readiness Badge
cast call $BADGE "supportsInterface(bytes4)(bool)" 0xb45a3c0e --rpc-url $RPC  # true (ERC-5192)
```

### 3B. On-chain negative test (simulation, free)
An account with no PQ key must be refused by the real registry:
```bash
cast call $BADGE "mint((uint8,uint8,uint8,bytes32,uint64),bytes)" \
  "(10,10,10,0x0000000000000000000000000000000000000000000000000000000000000000,9999999999)" 0x00 \
  --from 0x000000000000000000000000000000000000dEaD --rpc-url $RPC
cast sig "KeyNotRegistered()"        # the revert data must start with this selector
```

---------------------------------------------------------------------
## 4. On-chain positive test (real hybrid mint)

Produce a mint request for the prepared account (from the app step 4, or by hand):
```bash
cd app
cat > audit-input.json <<'JSON'
{ "hybridHistory": 10, "kemStatus": 0, "hygiene": 9 }
JSON
# minimal manual request: ask the contract for the exact bytes to sign
DEADLINE=$(( $(date +%s) + 900 ))
cast call $BADGE "mintMessage(address,(uint8,uint8,uint8,bytes32,uint64))(bytes)" \
  $EVM "(10,0,9,0x$(printf 'ab%.0s' {1..32}),$DEADLINE)" --rpc-url $RPC      # 202 bytes = 0x + 404 hex chars
```
Easier: use the app (section 5) to create `mint-request.json`. Then:
```bash
export QORE_MNEMONIC='your throwaway testnet mnemonic'
pnpm sign-mint mint-request.json            # prints a 0x… signature (4627 bytes = 9254 hex chars); no tx sent
pnpm sign-mint mint-request.json --send     # signs, then sends mint()
```
Verify:
```bash
cast call $BADGE "badgeOf(address)(uint256)" $EVM --rpc-url $RPC                       # 1
cast call $BADGE "readinessOf(address)((uint8,uint8,uint8,uint8,uint8,uint8,uint64,bytes32,bytes32))" $EVM --rpc-url $RPC
cast call $BADGE "locked(uint256)(bool)" 1 --rpc-url $RPC                                # true
cast call $BADGE "tokenURI(uint256)(string)" 1 --rpc-url $RPC | tr -d '"' | sed 's#data:application/json;base64,##' | base64 -d | jq .
```
Score must equal `35 + hybridHistory + kemStatus + hygiene`.

---------------------------------------------------------------------
## 5. Test the app

### 5A. Automated checks (no wallet)
```bash
cd app
pnpm test           # 16 tests: bech32 (BIP-173 vector), parsers (shapes from the REST docs), scoring, tier boundaries
pnpm typecheck      # fix any type errors from the QoreX / QoreSign packages first
pnpm build
```
### 5B. Run it
```bash
cp .env.example .env     # VITE_BADGE_ADDRESS=$BADGE
pnpm dev                 # http://localhost:5173  (QoreX extension must be able to inject on localhost)
```

### 5C. End-to-end test cases (manual, real testnet)

Test accounts: **U0** = funded QoreX account, no PQ key. **U1** = account with registered key **without** PoP (optional; see note). **U2** = fully prepared minter (section 2). **U3** = U2 after a successful mint.

| ID | Steps | Expected |
|---|---|---|
| E2E-01 | Open the app in a browser without QoreX → *Connect QoreX* | Red message "QoreX was not detected…". No crash. |
| E2E-02 | With QoreX (testnet) → *Connect QoreX* → approve | Native `qor1…` and EVM `0x…` shown. Banner says "same identity" **or** "not confirmed" (warning in the audit notes if different). |
| E2E-03 | U0: *Run audit* | Key binding 0/35, KEM 0/20; total low (≈6–12); tier **Q-VULNERABLE**; step 4 shows red "Key binding is 0/35…"; *Prepare mint request* disabled. |
| E2E-04 | U2: *Run audit* | Key binding **35/35**; notes mention +25 and +10; `mintable` → *Prepare mint request* enabled. |
| E2E-05 | U1 (if available): *Run audit* | Key binding **25/35**, note about missing proof of possession; mint disabled. |
| E2E-06 | U2: *Send hybrid proof tx* → approve in QoreX | JSON shows `code: 0`, `shield: "shielded"`, `onChainCheck.hasExactlyOneLayer: true`. |
| E2E-07 | Run `npx -y @qorechain/qore-cli pq status <txHash>` | `tier: pqc`, `verified: true`. Save output in `docs/`. |
| E2E-08 | Re-run audit after E2E-06 | Hybrid history > 0 (≥ 1 hybrid tx counted; allow a few blocks for indexing). |
| E2E-09 | Leave `VITE_BADGE_ADDRESS` unset → *Prepare mint request* | Error "Set VITE_BADGE_ADDRESS…". |
| E2E-10 | U2 with `.env` set → *Prepare mint request* | Download `mint-request.json`; `message` is `0x` + 404 hex chars (202 bytes); `audit.deadline` ≈ now+900 s. |
| E2E-11 | `pnpm sign-mint mint-request.json` | Prints `ML-DSA-87 signature: 4627 bytes (self-verified)` and a signature. |
| E2E-12 | Wrong mnemonic | Error "Mnemonic EVM address … != request minter". |
| E2E-13 | Right EVM key but PQ key ≠ registered key | Error "…NOT the key registered on chain…" (the section 2 ⚠ case). |
| E2E-14 | `pnpm sign-mint mint-request.json --send` | Prints mint tx hash; explorer shows success. Section 4 checks pass; score = 35 + components. |
| E2E-15 | Edit `audit.hybridHistory` in the JSON to 30, sign **the old message** and send | Reverts `BadPqcSignature` (simulate first with `cast call`). |
| E2E-16 | Wait > 15 min, then send the old request | Reverts `SignatureExpired(deadline, now)`. |
| E2E-17 | U3: send mint again (fresh request) | Reverts `AlreadyHasBadge(1)`. |
| E2E-18 | U3: `cast send $BADGE "transferFrom(address,address,uint256)" $EVM 0x…dEaD 1 --private-key …` (use `cast call` to avoid fees) | Reverts `Soulbound()`. Same for `approve`. |
| E2E-19 | U3: re-audit, build a new request (nonce is now 1), `sign-mint` **without** `--send`, then `cast send $BADGE "refresh((uint8,uint8,uint8,bytes32,uint64),bytes)" "(…)" 0x<sig>` | Same token id; `readinessOf` updated; `nonces` = 2; old signature now reverts `BadPqcSignature`. (`sign-mint --send` only calls `mint`.) |
| E2E-20 | U3: `cast send $BADGE "burn()"` then mint again | `badgeOf` = 0 after burn; second mint gets token id 2. |
| E2E-21 | Point `forge script … --rpc-url https://evm.qore.host` (mainnet) | Deploy script reverts "testnet only". |
| E2E-22 | Disconnect network / block `api-testnet.qore.host` → *Run audit* | Warnings listed on the card (no crash); scores computed from what was readable. |

All the revert cases can be checked for free with `cast call … --from $EVM` (simulation).

### 5D. Optional: automated browser test with the QoreX mock (untested sketch)
`@qorechain/qorex-wallet-mock` injects a fake QoreX (`profile: "current"`). It announces EVM as `network.qore.qorex.mock`, which `discoverQorexEip1193` ignores by design, so the app falls back to the **native lane** (address derived to 0x with a warning) — enough to test connect + audit.
```bash
pnpm add -D @qorechain/qorex-synpress @playwright/test && npx playwright install chromium
```
`app/e2e/smoke.spec.ts`:
```ts
import { qorexMockFixtures } from "@qorechain/qorex-synpress";
const test = qorexMockFixtures({ profile: "current" });
const { expect } = test;

test("connect and audit", async ({ page }) => {
  await page.goto("http://localhost:5173");
  await page.getByRole("button", { name: /Connect QoreX/ }).click();
  await expect(page.getByText(/qor1/)).toBeVisible();
  await page.getByRole("button", { name: "Run audit" }).click();
  await expect(page.getByText(/\/ 100/)).toBeVisible({ timeout: 20000 });
});
```
The mock uses the **public test mnemonic** — never fund it; its account will score low, which is the expected E2E-03 outcome.

---------------------------------------------------------------------
## 6. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `forge build` can't find `@openzeppelin/...` | run `./setup.sh` (needs `git init` + `forge install`); check `contracts/lib/` |
| Compile error in my contract/tests | not compiled by the author; send the error text and fix (likely small) |
| Deploy: *Missing or invalid parameters* | EVM window closed/exhausted/scoped → re-open (empty `allowed_targets`), wait 10 s |
| `PrecompileInactive` | wrong network (mainnet 9801) or testnet precompile list changed |
| `KeyNotRegistered` for QoreX user | EVM and native identities differ; register a key for the EVM identity (Route A/B) |
| `KeyPossessionNotProven` | registered without PoP; re-register with `MsgRegisterPQCKeyV2` / `register-key-v2` |
| `BadPqcSignature` | signed an old/different message, wrong key, or nonce changed; regenerate the request |
| App: "No native qor1… address" | QoreX native provider not exposed; update QoreX (extension ≥ 0.3.x) |
| Hybrid history stays 0 | testnet prunes old blocks, or `message.sender` search unsupported → see warnings on the audit card |
| `pnpm sign-mint`: "Unexpected QoreSign key shape" | API differs in your `@qorechain/qoresign` version; check its README for the secret-key field |
