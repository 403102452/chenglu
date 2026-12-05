#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
mkdir -p .build/module-cache test-output
swiftc -swift-version 5 -parse-as-library -module-cache-path .build/module-cache Sources/Core/*.swift Sources/App/ClaudeCoverageModel.swift Tests/claude_coverage/*.swift -o .build/claude-coverage-tests
.build/claude-coverage-tests
swiftc -swift-version 5 -parse-as-library -module-cache-path .build/module-cache Sources/Core/*.swift Sources/App/ClaudeCoverageModel.swift Tests/coverage_chain/main.swift -o .build/coverage-chain-tests
"$ROOT/../澄路官网/.venv/bin/python" -B Tests/coverage_chain.py
"$ROOT/Resources/node" "$ROOT/Tests/coverage_sandbox_chain.mjs"
