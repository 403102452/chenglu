#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.build/module-cache"
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" "$ROOT"/Sources/Core/*.swift "$ROOT/Tests/routine_control/main.swift" -o "$ROOT/.build/routine-control-tests"
"$ROOT/.build/routine-control-tests"
