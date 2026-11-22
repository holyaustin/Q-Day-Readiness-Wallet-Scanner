#!/usr/bin/env bash
# One-time setup. Needs: git, Node >= 22, pnpm (or npm), Foundry (https://getfoundry.sh).
set -euo pipefail
cd "$(dirname "$0")"
[ -d .git ] || git init -q
( cd contracts
  forge install foundry-rs/forge-std OpenZeppelin/openzeppelin-contracts@v5.1.0
  forge build && forge test )
( cd app && (command -v pnpm >/dev/null && pnpm install || npm install) )
echo "Done. Next: README.md -> 'Deploy' and 'Run the app'."
