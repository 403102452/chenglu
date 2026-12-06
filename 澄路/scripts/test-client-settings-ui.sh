#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d "$ROOT/.build/client-settings-ui-XXXXXX")
trap 'rm -rf "$TEST_DIR"' EXIT
python3 - "$ROOT/Sources/App/ChengluApp.swift" "$TEST_DIR/ChengluApp.swift" <<'PY'
import pathlib,sys
source=pathlib.Path(sys.argv[1]).read_text()
assert source.count('@main\nstruct ChengluApp')==1
pathlib.Path(sys.argv[2]).write_text(source.replace('@main\nstruct ChengluApp','struct ChengluApp'))
PY
# A private test bundle supplies the application identity required by macOS
# notification status; it is never installed or substituted for the client.
FIXTURE_APP="$TEST_DIR/SettingsFixture.app"
mkdir -p "$FIXTURE_APP/Contents/MacOS"
python3 - "$FIXTURE_APP/Contents/Info.plist" <<'PLIST'
import plistlib,sys
with open(sys.argv[1],'wb') as f:
    plistlib.dump({'CFBundleIdentifier':'com.fengyu.chenglu.settingsfixture','CFBundleExecutable':'SettingsFixture','CFBundleName':'SettingsFixture','CFBundlePackageType':'APPL','LSUIElement':True,'CFBundleVersion':'1'},f)
PLIST
APP=()
for FILE in "$ROOT"/Sources/App/*.swift; do
  if [ "$(basename "$FILE")" != ChengluApp.swift ]; then APP+=("$FILE"); fi
done
swiftc -swift-version 5 -parse-as-library -module-cache-path "$ROOT/.build/module-cache" \
  "$ROOT"/Sources/Core/*.swift "${APP[@]}" "$TEST_DIR/ChengluApp.swift" \
  "$ROOT/Tests/coverage_ui/Accessibility.swift" "$ROOT/Tests/client_settings_ui/main.swift" -framework SwiftUI -framework Charts \
  -framework Security -framework SystemConfiguration -framework WebKit -framework LocalAuthentication -o "$FIXTURE_APP/Contents/MacOS/SettingsFixture"
codesign --force --sign - "$FIXTURE_APP"
CHENGLU_HOME="$TEST_DIR/data" "$FIXTURE_APP/Contents/MacOS/SettingsFixture"
