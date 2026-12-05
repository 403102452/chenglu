#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WEB="$ROOT/../澄路官网"
mkdir -p "$ROOT/.build/module-cache"
swiftc -swift-version 5 -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT"/Sources/Core/*.swift "$ROOT/Tests/website_authority/main.swift" \
  -o "$ROOT/.build/website-authority-probe"
"$ROOT/Resources/node" --test "$ROOT/Business/tests/website-gateway.test.mjs"
CHENGLU_WEBSITE_SWIFT_PROBE="$ROOT/.build/website-authority-probe" \
  "$WEB/.venv/bin/python" -B "$WEB/tests/test_client_authority.py"
