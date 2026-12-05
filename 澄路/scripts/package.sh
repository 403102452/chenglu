#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/.build/package"
PACKAGE_TEMP=$(mktemp -d "$ROOT/.build/package/run.XXXXXX")
trap 'rm -rf "$PACKAGE_TEMP"' EXIT
STAGE="$PACKAGE_TEMP/澄路本机验证版-0.3.0"
mkdir -p "$STAGE/docs" "$STAGE/Resources" "$STAGE/test-output"
for NAME in 澄路 澄路网络恢复 澄路验证 澄路卸载; do
  codesign --verify --deep --strict "$ROOT/dist/$NAME.app"
  ditto "$ROOT/dist/$NAME.app" "$STAGE/$NAME.app"
done
cp "$ROOT/README.md" "$STAGE/使用说明.md"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/THIRD_PARTY_NOTICES.md"
cp "$ROOT/docs/verification.md" "$ROOT/docs/implementation-state.md" "$ROOT/docs/parity-ledger.md" "$ROOT/docs/network-probe-sources.md" "$ROOT/docs/local-updates.md" "$STAGE/docs/"
cp "$ROOT/docs/local-business-flows.md" "$ROOT/docs/protection-review.md" "$STAGE/docs/"
cp "$ROOT/docs/acceptance-cases.json" "$STAGE/docs/"
cp "$ROOT/Resources/Mihomo-LICENSE.txt" "$ROOT/Resources/Node-LICENSE.txt" "$STAGE/Resources/"
for RECORD in business-final.tap notifications-core-final.txt core-final.txt update-suite-final.tap update-full-package.json integration-final.txt business-agent-final.txt pf-syntax-final.txt captive-final.txt wifi-core-validation.txt clock-permission-final.txt clock-network-final.txt clock-network.json; do
  cp "$ROOT/test-output/$RECORD" "$STAGE/test-output/"
done
cp "$ROOT/test-output/process-final.txt" "$ROOT/test-output/local-business-ui.json" "$ROOT/test-output/native-notifications-status.json" "$STAGE/test-output/"
cp "$ROOT/test-output/account-secrets-native-reader.json" "$STAGE/test-output/"
cp "$ROOT/test-output/service-install-final.tap" "$ROOT/test-output/service-install-permission.json" "$STAGE/test-output/"
cp "$ROOT/test-output/device-recovery-ui.json" "$STAGE/test-output/"
cp "$ROOT/test-output/user-removal-final.txt" "$STAGE/test-output/"
cp "$ROOT/test-output/uninstall-bundle-identity.json" "$STAGE/test-output/"
cp "$ROOT/test-output/help-core-final.txt" "$STAGE/test-output/"
cp "$ROOT/test-output/traffic-core-final.txt" "$ROOT/test-output/traffic-business-final.tap" "$STAGE/test-output/"
cp "$ROOT/test-output/node-screening-core.txt" "$ROOT/test-output/node-screening-integration.txt" "$ROOT/test-output/node-screening-integration.json" "$STAGE/test-output/"
cp "$ROOT/docs/node-screening.md" "$ROOT/docs/claude-coverage.md" "$STAGE/docs/"
cp "$ROOT/test-output/node-reputation-core.txt" "$ROOT/test-output/claude-coverage-ui.json" "$STAGE/test-output/"
cp "$ROOT/docs/network-conflicts.md" "$STAGE/docs/"
cp "$ROOT/test-output/network-conflicts.txt" "$STAGE/test-output/"
cp "$ROOT/docs/website-parity-20261204.md" "$ROOT/docs/infrastructure-preparation.md" "$ROOT/docs/claude-network-evidence-20261204.md" "$STAGE/docs/"
cp "$ROOT/test-output/delivery-ui.json" "$ROOT/test-output/delivery-final.tap" "$ROOT/test-output/device-binding-review.tap" "$STAGE/test-output/"
cp "$ROOT/test-output/native-preflight-edge-fix-20261204.json" "$ROOT/test-output/business-latest-isolated-audit-20261204.json" "$ROOT/test-output/native-rebuild-source-manifest.json" "$STAGE/test-output/"
cp "$ROOT/test-output/native-business-help-20261204.json" "$ROOT/test-output/mail-relay-verification-20261204.json" "$ROOT/test-output/mail-relay-tests.tap" "$ROOT/test-output/business-mail-relay-regression.tap" "$STAGE/test-output/"
cp "$ROOT/test-output/native-node-screening-20261204.json" "$ROOT/test-output/tray-policy.txt" "$ROOT/test-output/tray-notification-policy.txt" "$ROOT/test-output/business-tray-regression.tap" "$ROOT/test-output/core-tray-regression.txt" "$ROOT/test-output/tray-verification-20261204.json" "$STAGE/test-output/"
cp "$ROOT/test-output/settings-recovery.txt" "$ROOT/test-output/settings-recovery-verification-20261204.json" "$STAGE/test-output/"
cp "$ROOT/test-output/snapshot-business.tap" "$ROOT/test-output/snapshot-core.txt" "$ROOT/test-output/snapshot-settings_recovery.txt" "$ROOT/test-output/snapshot-tray_policy.txt" "$ROOT/test-output/snapshot-notifications_probe.txt" "$ROOT/test-output/snapshot-website_authority.txt" "$ROOT/test-output/release-source-manifest-20261204-storage.json" "$ROOT/test-output/snapshot-verification-20261204-storage.json" "$STAGE/test-output/"
cp "$ROOT/test-output/ticket-reliability.tap" "$ROOT/test-output/business-ticket-final.tap" "$ROOT/test-output/ticket-release-source-manifest.json" "$ROOT/test-output/ticket-flow-verification-20261204.json" "$ROOT/test-output/ticket-ui-result.json" "$ROOT/test-output/ticket-ui-lifecycle-result.json" "$STAGE/test-output/"
cp "$ROOT/docs/attachment-verification-20261204.md" "$ROOT/docs/native-integration-20261204.md" "$STAGE/docs/"
for RECORD in attachment-targeted.tap business-attachments-regression.tap native-integration-core-20261204.txt business-native-integration-20261204.tap native-authority-integration-20261204.txt native-integration-ui-20261204.json native-integration-build-20261204.txt native-integration-qa-20261204.txt native-integration-source-20261204.json; do
  cp "$ROOT/test-output/$RECORD" "$STAGE/test-output/"
done
cp "$ROOT/docs/multiple-attachments-20261204.md" "$STAGE/docs/"
for RECORD in multiple-attachments-targeted.tap business-multiple-attachments.tap multiple-attachments-native-ui.json multiple-attachments-build.txt multiple-attachments-build-qa.txt multiple-attachments-source.json multiple-attachments-release-inputs.json; do
  cp "$ROOT/test-output/$RECORD" "$STAGE/test-output/"
done
cp "$ROOT/docs/attachment-chunks-20261204.md" "$STAGE/docs/"
for RECORD in attachment-chunks-targeted.tap attachment-chunks-native-ui.json business-resume-final.tap resume-final-build.txt resume-final-source.json core-global-review.txt node-screening-global-review.txt global-egress-integration.json global-claude-review-20261204.json; do
  cp "$ROOT/test-output/$RECORD" "$STAGE/test-output/"
done
cp "$ROOT/docs/managed-network-compatibility-20261204.md" "$STAGE/docs/"
cp "$ROOT/test-output/business-managed-network.tap" "$ROOT/test-output/managed-network-source.json" "$STAGE/test-output/"
cp "$ROOT/docs/ingress-business-bridge-20261204.md" "$STAGE/docs/"
cp "$ROOT/test-output/business-ingress-regression.tap" "$ROOT/test-output/ingress-business-ui.json" "$ROOT/test-output/ingress-business-verification.json" "$STAGE/test-output/"
mkdir -p "$STAGE/Ingress"
cp -R "$ROOT/Ingress/src" "$STAGE/Ingress/"
cp "$ROOT/Ingress/README.md" "$ROOT/Ingress/package.json" "$ROOT/Ingress/config.example.json" "$ROOT/Ingress/chenglu-ingress.service" "$ROOT/Ingress/chenglu-ingress-control.service" "$ROOT/Ingress/remote-control.example.json" "$STAGE/Ingress/"
cp "$ROOT/Ingress/entry-relay.example.json" "$ROOT/Ingress/chenglu-entry-relay.service" "$STAGE/Ingress/"
mkdir -p "$STAGE/scripts"
cp "$ROOT/scripts/unpack-vps.py" "$STAGE/scripts/"
mkdir -p "$STAGE/测试资料"
python3 - "$ROOT" "$STAGE" <<'PY'
from pathlib import Path
import sys
root,stage=map(Path,sys.argv[1:])
fixture=(root/'Tests/claude_ui_fixture.mjs').read_text().replace("'../Business/src/","'../澄路.app/Contents/Resources/Business/src/")
(stage/'测试资料/claude_ui_fixture.mjs').write_text(fixture)
launcher=stage/'演示Claude保障.command'
launcher.write_bytes((root/'scripts/claude-demo.command').read_bytes())
launcher.chmod(0o755)
PY
cp "$ROOT/test-output/speed-core-final.txt" "$ROOT/test-output/speed-integration-final.txt" "$ROOT/test-output/speed-integration.json" "$STAGE/test-output/"
OUTPUT="${CHENGLU_PACKAGE_OUTPUT:-$ROOT/dist/澄路-0.3.0-本机验证版-macOS-arm64.zip}"
ditto -c -k --sequesterRsrc --keepParent "$STAGE" "$OUTPUT"
shasum -a 256 "$OUTPUT" > "$OUTPUT.sha256"
python3 "$ROOT/scripts/verify-package.py" "$OUTPUT"
echo "Packaged: $OUTPUT"
