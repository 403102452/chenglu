#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.build/module-cache" "$ROOT/test-output/network-status-ui"
# Actual view, injected dependencies. No AppModel, BusinessRuntime or live factory.
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" "$ROOT"/Sources/Core/*.swift "$ROOT/Sources/App/ManagedNetworkModel.swift" "$ROOT/Sources/App/ManagedNetworkView.swift" "$ROOT/Tests/network_status_ui/main.swift" -framework AppKit -framework SwiftUI -o "$ROOT/.build/network-status-ui-tests"
"$ROOT/.build/network-status-ui-tests" "$ROOT/test-output/network-status-ui"
