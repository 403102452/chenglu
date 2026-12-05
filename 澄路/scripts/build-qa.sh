#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUTPUT="${CHENGLU_BUILD_OUTPUT:-$ROOT/dist}"
APP="$OUTPUT/澄路.app"
QA="$OUTPUT/澄路验证.app"
codesign --verify --deep --strict "$APP"
ditto "$APP" "$QA"
python3 - "$QA" <<'PY'
from pathlib import Path
import plistlib,sys
file=Path(sys.argv[1])/'Contents/Info.plist'
p=plistlib.loads(file.read_bytes())
p.update(CFBundleIdentifier='com.fengyu.chenglu.qa',CFBundleName='澄路验证',CFBundleDisplayName='澄路验证',ChengluValidation=True)
file.write_bytes(plistlib.dumps(p))
PY
codesign --force --deep --sign - "$QA"
codesign --verify --deep --strict "$QA"
echo "Built isolated-identity QA bundle: $QA"
