"""Exercise the actual packaged helper without privilege or system mutations."""
import json
import os
from pathlib import Path
import subprocess

assert os.geteuid() != 0, 'Never run this check as root'
root = Path(__file__).resolve().parent.parent
helper = root / 'dist' / '\u6f84\u8def.app' / 'Contents/MacOS/ChengluHelper'
paths = [Path('/Library/Application Support/Chenglu/System'),
         Path('/Library/Application Support/Chenglu/.chenglu-system-management.lock'),
         Path('/Library/LaunchDaemons/com.fengyu.chenglu.daemon.plist'),
         Path('/var/run/com.fengyu.chenglu.sock')]

def state():
    values = []
    for path in paths:
        try:
            st = path.lstat()
            values.append((st.st_ino, st.st_mode, st.st_uid, st.st_mtime_ns))
        except FileNotFoundError:
            values.append(None)
        except PermissionError:
            values.append('not-readable-without-root')
    return values

before = state()
for command in ['install-guard', 'uninstall-guard', 'guard-control']:
    args = [str(helper), command, str(os.getuid())]
    if command == 'guard-control':
        args.append('/nonexistent/chenglu-denial-fixture.json')
    result = subprocess.run(args, capture_output=True, text=True, timeout=8)
    assert result.returncode != 0 and '\u7ba1\u7406\u5458\u6388\u6743' in result.stderr, command
worker = subprocess.run([str(helper), 'screening-worker'], capture_output=True, timeout=8)
assert worker.returncode != 0, 'ordinary user started protected screening worker'
website = subprocess.run([str(helper), 'website-fetch'], capture_output=True, timeout=8)
assert website.returncode != 0, 'ordinary user started website bootstrap worker'
activation = subprocess.run([str(helper), 'website-activate-worker'], capture_output=True, timeout=8)
assert activation.returncode != 0, 'ordinary user started website activation worker'
assert state() == before, 'System service paths changed during permission denial check'
record = dict(checks=1, operations=6, permissionDenied=True,
              readableSystemPathsUnchanged=True,
              unreadablePathCount=before.count('not-readable-without-root'),
              scope='actual packaged helper, ordinary user, no authorization prompt')
(root / 'test-output/service-install-permission.json').write_text(json.dumps(record, indent=2) + '\n')
print('PASS ordinary user cannot install, uninstall, control the privileged service or start a protected worker')
