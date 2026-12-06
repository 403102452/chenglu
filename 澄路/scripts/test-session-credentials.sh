#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
mkdir -p .build/module-cache
swiftc -swift-version 5 -module-cache-path .build/module-cache Sources/Core/*.swift Tests/session_credentials/main.swift -o .build/session-credentials-tests
.build/session-credentials-tests
