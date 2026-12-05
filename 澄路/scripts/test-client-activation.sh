#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
mkdir -p .build/module-cache
swiftc -swift-version 5 -module-cache-path .build/module-cache Sources/Core/*.swift Tests/client_activation/main.swift -framework Security -framework SystemConfiguration -o .build/client-activation-tests
.build/client-activation-tests
Resources/node --test Business/tests/client-activation.test.mjs
