#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.build/module-cache" "$ROOT/test-output"
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT"/Sources/Core/*.swift "$ROOT/Sources/App/WebsiteAccountsModel.swift" \
  "$ROOT/Tests/native_authority_chain/main.swift" -o "$ROOT/.build/native-authority-chain"
"$ROOT/../澄路官网/.venv/bin/python" -B "$ROOT/Tests/native_authority_chain.py"
