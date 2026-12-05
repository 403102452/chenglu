#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/test-output/account-login"
mkdir -p "$OUT" "$ROOT/.build/module-cache"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT/Sources/Core/AccountLoginPolicy.swift" "$ROOT/Tests/account_login/main.swift" -o "$OUT/policy-test"
"$OUT/policy-test"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT/Sources/Core/AccountLoginPolicy.swift" "$ROOT/Tests/account_login_webkit/main.swift" \
  -framework WebKit -framework AppKit -o "$OUT/webkit-test"
"$OUT/webkit-test"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT/Sources/Core/AccountLoginPolicy.swift" "$ROOT/Sources/App/AccountLoginMailCard.swift" \
  "$ROOT/Tests/account_login_mail_card/main.swift" -framework AppKit -o "$OUT/mail-card-test"
"$OUT/mail-card-test" "$OUT"
