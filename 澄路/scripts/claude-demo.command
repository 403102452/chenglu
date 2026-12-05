#!/bin/bash
set -euo pipefail
DEMO_ROOT=$(cd "$(dirname "$0")" && pwd)
exec "$DEMO_ROOT/澄路.app/Contents/Resources/node" "$DEMO_ROOT/测试资料/claude_ui_fixture.mjs"
