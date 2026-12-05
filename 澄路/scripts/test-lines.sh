#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
mkdir -p .build/module-cache test-output
swiftc -swift-version 5 -module-cache-path .build/module-cache Sources/Core/*.swift Tests/line_selection/main.swift -o .build/line-selection-tests
.build/line-selection-tests
swiftc -swift-version 5 -parse-as-library -module-cache-path .build/module-cache Sources/Core/*.swift Tests/speed_probe/main.swift -o .build/speed-probe
.build/speed-probe
python3 Tests/speed_integration.py
swiftc -swift-version 5 -parse-as-library -module-cache-path .build/module-cache Sources/Core/*.swift Tests/node_screening/main.swift -o .build/node-screening-probe
.build/node-screening-probe
