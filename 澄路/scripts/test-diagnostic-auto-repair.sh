#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d "$ROOT/.build/diagnostic-auto-repair-XXXXXX")
trap 'rm -rf "$TEST_DIR"' EXIT
# Compile the real app model and views with a CLI test entry point.
python3 - "$ROOT/Sources/App/ChengluApp.swift" "$TEST_DIR/ChengluApp.swift" <<'PY'
import pathlib,sys
source=pathlib.Path(sys.argv[1]).read_text()
assert source.count('@main\nstruct ChengluApp')==1
pathlib.Path(sys.argv[2]).write_text(source.replace('@main\nstruct ChengluApp','struct ChengluApp'))
PY
APP=()
for FILE in "$ROOT"/Sources/App/*.swift; do
  if [ "$(basename "$FILE")" != ChengluApp.swift ]; then APP+=("$FILE"); fi
done
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT"/Sources/Core/*.swift "${APP[@]}" "$TEST_DIR/ChengluApp.swift" \
  "$ROOT/Tests/diagnostic_auto_repair/main.swift" -framework SwiftUI -framework Charts \
  -framework Security -framework SystemConfiguration -framework WebKit -framework LocalAuthentication -o "$TEST_DIR/tests"
CHENGLU_HOME="$TEST_DIR/data" "$TEST_DIR/tests"
