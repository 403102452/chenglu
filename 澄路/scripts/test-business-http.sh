#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.build/module-cache" "$ROOT/test-output"
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT"/Sources/Core/*.swift "$ROOT/Tests/business_http/main.swift" -o "$ROOT/.build/business-http-tests"
python3 "$ROOT/Tests/business_http.py"
