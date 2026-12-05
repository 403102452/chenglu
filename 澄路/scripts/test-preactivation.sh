#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.build/module-cache"
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" "$ROOT"/Sources/Core/*.swift "$ROOT/Tests/preactivation_control/main.swift" -framework Security -o "$ROOT/.build/preactivation-tests"
codesign --force --options runtime --sign - "$ROOT/.build/preactivation-tests"
"$ROOT/.build/preactivation-tests"
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" "$ROOT"/Sources/Core/*.swift "$ROOT/Sources/System/SystemOperations.swift" "$ROOT/Tests/preactivation_control/commands.swift" -framework SystemConfiguration -o "$ROOT/.build/preactivation-command-tests"
"$ROOT/.build/preactivation-command-tests"
