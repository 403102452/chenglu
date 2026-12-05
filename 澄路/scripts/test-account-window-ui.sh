#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.build/module-cache" "$ROOT/test-output/account-window-ui"
# Deliberately omit AppModel and WebsiteAccountsDependencies.live. The test hosts
# the actual view while substituting all network, browser and clipboard effects.
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT"/Sources/Core/*.swift "$ROOT/Sources/App/WebsiteAccountsModel.swift" \
  "$ROOT/Sources/App/WebsiteAccountsView.swift" "$ROOT/Tests/account_window_ui/main.swift" \
  -framework AppKit -framework SwiftUI -o "$ROOT/.build/account-window-ui-tests"
"$ROOT/.build/account-window-ui-tests" "$ROOT/test-output/account-window-ui"
