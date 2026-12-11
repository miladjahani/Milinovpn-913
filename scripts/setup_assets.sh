#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p assets/tor
if [[ ! -f assets/tor/bridges.json ]]; then
  printf '{"bridges":[]}\n' > assets/tor/bridges.json
fi
if [[ -f worker/package-lock.json ]]; then
  (cd worker && npm ci)
else
  (cd worker && npm install)
fi
(cd worker && npm run minify)
