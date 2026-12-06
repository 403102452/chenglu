#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# Keep one certificate identity across releases so macOS can retain Keychain
# and Accessibility trust. Never weaken a requirement to identifier-only.
SIGN_IDENTITY="${CHENGLU_CODESIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "-" ]; then
  if [ "${CHENGLU_REQUIRE_STABLE_SIGNING:-${CHENGLU_WEBSITE_REQUIRED:-1}}" = "1" ]; then
    echo "A stable code-signing certificate is required; refusing an ad-hoc customer build." >&2
    exit 1
  fi
  echo "Local ad-hoc build: macOS may require Keychain and Accessibility approval again after an update." >&2
else
  if [[ ! "$SIGN_IDENTITY" =~ ^[A-Fa-f0-9]{40}$ ]] || ! /usr/bin/security find-identity -v -p codesigning | /usr/bin/grep -Fqi -- "$SIGN_IDENTITY"; then
    echo "CHENGLU_CODESIGN_IDENTITY must be an available valid certificate SHA-1." >&2
    exit 1
  fi
fi
BUILD="$ROOT/.build"
OUTPUT="${CHENGLU_BUILD_OUTPUT:-$ROOT/dist}"
APP="$OUTPUT/澄路.app"
RECOVERY="$OUTPUT/澄路网络恢复.app"
UNINSTALLER="$OUTPUT/澄路卸载.app"
mkdir -p "$BUILD/module-cache" "$APP/Contents/MacOS" "$APP/Contents/Resources"
"$ROOT/Resources/node" "$ROOT/scripts/release.mjs" init-key
python3 "$ROOT/scripts/build-provenance.py" capture "$APP/Contents/Resources/build-provenance.json"
CORE=("$ROOT"/Sources/Core/*.swift)
swiftc -swift-version 5 -O -target arm64-apple-macos14.0 -module-cache-path "$BUILD/module-cache" \
  "$ROOT/Sources/Relaunch/main.swift" -framework AppKit -o "$APP/Contents/MacOS/ChengluRelaunch"
swiftc -swift-version 5 -O -target arm64-apple-macos14.0 -module-cache-path "$BUILD/module-cache" \
  "${CORE[@]}" "$ROOT/Sources/Updater/main.swift" -o "$APP/Contents/MacOS/ChengluUpdater"
swiftc -swift-version 5 -O -target arm64-apple-macos14.0 -module-cache-path "$BUILD/module-cache" \
  "${CORE[@]}" "$ROOT"/Sources/System/*.swift "$ROOT/Sources/Helper/main.swift" -framework SystemConfiguration -o "$APP/Contents/MacOS/ChengluHelper"
swiftc -swift-version 5 -O -parse-as-library -target arm64-apple-macos14.0 -module-cache-path "$BUILD/module-cache" \
  "${CORE[@]}" "$ROOT"/Sources/App/*.swift -framework SwiftUI -framework Charts -framework Security -framework SystemConfiguration -framework WebKit -framework LocalAuthentication -o "$APP/Contents/MacOS/Chenglu"
swiftc -swift-version 5 -O -target arm64-apple-macos14.0 -module-cache-path "$BUILD/module-cache" \
  "${CORE[@]}" "$ROOT/Sources/CLI/main.swift" -o "$APP/Contents/MacOS/ChengluCLI"
mkdir -p "$APP/Contents/Resources/Business"
cp -R "$ROOT/Business/src" "$ROOT/Business/public" "$APP/Contents/Resources/Business/"
if [ -d "$ROOT/Business/data" ]; then cp -R "$ROOT/Business/data" "$APP/Contents/Resources/Business/"; fi
if [ "${CHENGLU_WEBSITE_REQUIRED:-1}" = "1" ]; then
  printf 'Website authority required\n' > "$APP/Contents/Resources/Business/require-website-authority"
else
  rm -f "$APP/Contents/Resources/Business/require-website-authority"
fi
cp "$ROOT/Resources/node" "$APP/Contents/Resources/node"
cp "$ROOT/Resources/Node-LICENSE.txt" "$APP/Contents/Resources/Node-LICENSE.txt"
cp "$ROOT/Resources/mihomo" "$APP/Contents/Resources/mihomo"
cp "$ROOT/Resources/update-public-key.b64" "$APP/Contents/Resources/update-public-key.b64"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"; fi
if [ -f "$ROOT/Resources/Mihomo-LICENSE.txt" ]; then cp "$ROOT/Resources/Mihomo-LICENSE.txt" "$APP/Contents/Resources/Mihomo-LICENSE.txt"; fi
python3 "$ROOT/scripts/build-provenance.py" check "$APP/Contents/Resources/build-provenance.json"
python3 - "$APP" "$RECOVERY" "$UNINSTALLER" "$ROOT/release.json" <<'PY'
import sys,plistlib,pathlib,shutil,os,re,json
app=pathlib.Path(sys.argv[1]);recovery=pathlib.Path(sys.argv[2])
uninstaller=pathlib.Path(sys.argv[3])
release=json.loads(pathlib.Path(sys.argv[4]).read_text())
version=os.environ.get('CHENGLU_VERSION',release['version']);build=os.environ.get('CHENGLU_BUILD',str(release['build']))
if not re.fullmatch(r'(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})',version) or not build.isdigit() or not 0<int(build)<=2000000000: raise SystemExit('Invalid release version/build')
info={'CFBundleIdentifier':'com.fengyu.chenglu','CFBundleName':'澄路','CFBundleDisplayName':'澄路','CFBundleExecutable':'Chenglu','CFBundlePackageType':'APPL','CFBundleShortVersionString':'0.3.0','CFBundleVersion':'3','LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True,'CFBundleIconFile':'AppIcon','NSAppTransportSecurity':{'NSAllowsLocalNetworking':True},'NSHumanReadableCopyright':'© 2026 冯钰. Built with Mihomo.'}
info.update(CFBundleShortVersionString=version,CFBundleVersion=str(int(build)))
provenance=json.loads((app/'Contents/Resources/build-provenance.json').read_text())
provenance.update(version=version,build=int(build))
(app/'Contents/Resources/build-provenance.json').write_text(json.dumps(provenance,ensure_ascii=False,indent=2)+'\n')
info['ChengluSourceSHA256']=provenance['sourceSHA256']
info['ChengluSupportsUninstall']=True
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
shutil.copytree(app,recovery,dirs_exist_ok=True)
info.update(CFBundleIdentifier='com.fengyu.chenglu.recovery',CFBundleName='澄路网络恢复',CFBundleDisplayName='澄路网络恢复',ChengluRecovery=True)
(recovery/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
shutil.copytree(app,uninstaller,dirs_exist_ok=True)
info.pop('ChengluRecovery',None)
info.update(CFBundleIdentifier='com.fengyu.chenglu.uninstaller',CFBundleName='澄路卸载',CFBundleDisplayName='澄路卸载',ChengluUninstaller=True)
(uninstaller/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
PY
for BUNDLE in "$APP" "$RECOVERY" "$UNINSTALLER"; do
  chmod 755 "$BUNDLE/Contents/MacOS/Chenglu" "$BUNDLE/Contents/MacOS/ChengluHelper" "$BUNDLE/Contents/Resources/mihomo"
  chmod 755 "$BUNDLE/Contents/Resources/node"
  codesign --force --sign "$SIGN_IDENTITY" "$BUNDLE/Contents/Resources/node"
  codesign --force --sign "$SIGN_IDENTITY" "$BUNDLE/Contents/Resources/mihomo"
  codesign --force --sign "$SIGN_IDENTITY" "$BUNDLE/Contents/MacOS/ChengluCLI"
  codesign --force --sign "$SIGN_IDENTITY" "$BUNDLE/Contents/MacOS/ChengluUpdater"
  codesign --force --sign "$SIGN_IDENTITY" "$BUNDLE/Contents/MacOS/ChengluRelaunch"
  codesign --force --sign "$SIGN_IDENTITY" "$BUNDLE/Contents/MacOS/ChengluHelper"
  codesign --force --options runtime --sign "$SIGN_IDENTITY" "$BUNDLE"
  codesign --verify --deep --strict "$BUNDLE"
done
echo "Built: $APP"
