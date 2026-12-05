"""Verify every delivered regular file against the current build/docs evidence."""
from pathlib import Path
import hashlib
import json
import re
import zipfile
import sys

root = Path(__file__).resolve().parent.parent
archive = Path(sys.argv[1]).resolve() if len(sys.argv)>1 else root / 'dist/澄路-0.2.0-本机验证版-macOS-arm64.zip'
count = total = 0
delivered = set()
with zipfile.ZipFile(archive) as bundle:
    assert bundle.testzip() is None, 'Corrupt ZIP entry'
    for entry in bundle.infolist():
        name = entry.filename
        if not entry.flag_bits & 0x800:
            try:
                name = name.encode('cp437').decode('utf-8')
            except UnicodeError:
                pass
        if entry.is_dir() or name.startswith('__MACOSX/'):
            continue
        parts = Path(name).parts
        assert len(parts) > 1 and '..' not in parts
        assert not {'signing-key.pem', 'secrets.json', '.local-release'} & set(parts)
        assert not name.endswith(('.sqlite', '.sqlite-wal', '.sqlite-shm'))
        relative = Path(*parts[1:])
        delivered.add(relative)
        if parts[1].endswith('.app'):
            source = root / 'dist' / relative
        elif parts[1] == '使用说明.md':
            source = root / 'README.md'
        elif relative == Path('演示Claude保障.command'):
            source = root / 'scripts/claude-demo.command'
        elif relative == Path('测试资料/claude_ui_fixture.mjs'):
            source = root / 'Tests/claude_ui_fixture.mjs'
        else:
            source = root / relative
        assert source.is_file(), str(relative)
        data = bundle.read(entry)
        expected = source.read_bytes()
        if relative == Path('测试资料/claude_ui_fixture.mjs'):
            expected = source.read_text().replace("'../Business/src/", "'../澄路.app/Contents/Resources/Business/src/").encode()
        assert hashlib.sha256(data).digest() == hashlib.sha256(expected).digest(), str(relative)
        count += 1
        total += len(data)
required = {Path('THIRD_PARTY_NOTICES.md'), Path('Resources/Mihomo-LICENSE.txt'), Path('Resources/Node-LICENSE.txt'), Path('使用说明.md')}
assets = re.findall(r'(?:src|href)="/([^"?#]+)"', (root / 'Business/public/index.html').read_text())
for app in ['澄路', '澄路验证', '澄路网络恢复', '澄路卸载']:
    for path in ['Contents/Info.plist', 'Contents/MacOS/Chenglu', 'Contents/MacOS/ChengluHelper', 'Contents/MacOS/ChengluCLI', 'Contents/MacOS/ChengluUpdater', 'Contents/Resources/node', 'Contents/Resources/mihomo', 'Contents/Resources/Mihomo-LICENSE.txt', 'Contents/Resources/Node-LICENSE.txt', 'Contents/Resources/update-public-key.b64', 'Contents/Resources/Business/src/server.mjs', 'Contents/Resources/Business/public/index.html']:
        required.add(Path(app + '.app') / path)
    for asset in assets:
        required.add(Path(app + '.app') / 'Contents/Resources/Business/public' / asset)
    # Static asset checks alone miss transitive imports and image-worker vendors.
    for folder in ['src', 'public']:
        for source in (root / 'Business' / folder).rglob('*'):
            if source.is_file():
                required.add(Path(app + '.app') / 'Contents/Resources/Business' / source.relative_to(root / 'Business'))
assert required <= delivered, 'Missing required package files: ' + ', '.join(str(p) for p in sorted(required - delivered))
record = dict(archive=archive.name, sha256=hashlib.sha256(archive.read_bytes()).hexdigest(),
              size=archive.stat().st_size, matchingFiles=count, matchingSourceBytes=total,
              privateSigningKeyNotBundled=True, requiredFilesPresent=True)
(root / 'test-output/package-verification.json').write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n')
print(json.dumps(record, ensure_ascii=False))
