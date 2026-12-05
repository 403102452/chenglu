#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.build/module-cache" "$ROOT/test-output"
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" "$ROOT"/Sources/Core/*.swift "$ROOT/Sources/App/ManagedNetworkModel.swift" "$ROOT/Tests/network_status/main.swift" -o "$ROOT/.build/network-status-tests"
"$ROOT/.build/network-status-tests"
