"""Record build inputs and reject source changes during compilation."""
import hashlib
import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

def inputs():
    paths = []
    for name in ('Sources', 'Business/src', 'Business/public', 'Business/data', 'scripts'):
        folder = ROOT / name
        paths.extend(p for p in folder.rglob('*') if p.is_file() and '__pycache__' not in p.parts)
    paths.extend(ROOT / name for name in ('release.json', 'Resources/node', 'Resources/mihomo', 'Resources/AppIcon.icns', 'Resources/update-public-key.b64'))
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(set(paths)) if p.is_file()}

def main():
    action, destination = sys.argv[1:]
    path = Path(destination)
    files = inputs()
    if action == 'check':
        if json.loads(path.read_text())['files'] != files:
            raise SystemExit('Build inputs changed during compilation; rebuild before delivery.')
        print('Build input hashes verified')
        return
    if action != 'capture':
        raise SystemExit('Use capture or check')
    version = json.loads((ROOT / 'release.json').read_text())
    record = dict(version, capturedAt=datetime.now(timezone.utc).isoformat(), files=files,
                  sourceSHA256=hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest(),
                  gitCommit=None, gitStatus='unversioned-local-source')
    if (ROOT / '.git').exists() or (ROOT.parent / '.git').exists():
        record['gitCommit'] = subprocess.check_output(['git', '-C', str(ROOT), 'rev-parse', 'HEAD'], text=True).strip()
        record['gitStatus'] = 'dirty' if subprocess.check_output(['git', '-C', str(ROOT), 'status', '--porcelain'], text=True).strip() else 'clean'
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n')
    print('Build source SHA-256:', record['sourceSHA256'])

if __name__ == '__main__':
    main()
