# AI Usage Disclosure

**Tool:** Claude (Anthropic), used as a coding assistant in a chat session.

**What the AI did**
- Read the public QoreChain documentation (kits page, wallet setup, MCP server, EVM precompiles, Asset Kit,
  QoreX integrations, PQC library, QoreSign, REST reference) and designed the architecture from it.
- Wrote the Solidity contract, the Foundry tests, the deploy script, the TypeScript scoring engine and its tests,
  the React app, the signing CLI and this documentation.
- Ran the TypeScript unit tests (`app/test`) in its own sandbox (16 passing).

**What the AI could NOT do (so a human must verify)**
- It had no network, so it did **not** compile or run the Solidity/Foundry code, did not run `npm install`, did not
  build the web app, and did not touch the QoreChain testnet.
- The scoring rubric is the AI's own design; QoreChain does not publish one.

**Human responsibilities:** review all code, run `forge test` and the fork tests, deploy, perform the hybrid
transaction, and confirm hackathon-specific requirements against https://build.qorechain.io/rules.

Third-party code is used as a dependency only (see README → Attributions).
