#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
mkdir -p .build/module-cache test-output/coverage-native-ui
swiftc -swift-version 5 -parse-as-library -module-cache-path .build/module-cache Sources/Core/*.swift Sources/App/ClaudeCoverageModel.swift Sources/App/ClaudeCoverageView.swift Tests/claude_coverage/Fixture.swift Tests/coverage_ui/*.swift -framework AppKit -framework SwiftUI -o .build/coverage-ui-tests
.build/coverage-ui-tests "$ROOT/test-output/coverage-native-ui"
