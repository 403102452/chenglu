#!/usr/bin/env python3
"""Consistent SQLite backups and non-destructive restore into a new directory."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import sys

ROOT = Path(__file__).resolve().parents[1]
REQUIRED = {'users', 'sessions', 'products', 'orders', 'order_events', 'tickets',
            'messages', 'settings', 'audit', 'rate_limits', 'idempotency',
            'wallet_ledger', 'topups', 'withdrawals', 'money_receipts',
            'mailbox_batches', 'account_inventory', 'inventory_events',
            'quote_history', 'account_renewals', 'registration_jobs', 'payment_intents', 'mailbox_jobs', 'account_credentials'}
# Older backups remain readable; new tables, when present, are included in the
# record-by-record integrity comparison and restored alongside the core tables.
OPTIONAL = {'account_login_attempts','supply_schedules','supply_tasks','supply_requests','supply_workers','account_health','support_requests','checkout_requests','order_components','component_refunds','upstream_tasks','upstream_task_events','client_licenses', 'client_devices', 'client_renewals', 'client_usage', 'client_feedback', 'supplier_expenses', 'supplier_expense_voids', 'email_auth_challenges', 'verified_customer_emails'}


class RecoveryError(Exception):
    pass


def readonly(path):
    path = Path(path).resolve()
    if not path.is_file():
        raise RecoveryError('源数据库不存在；不会自动创建空库。')
    connection = sqlite3.connect(path.as_uri() + '?mode=ro', uri=True, timeout=10)
    connection.execute('PRAGMA query_only=ON')
    return connection


def inspect(connection):
    if connection.execute('PRAGMA integrity_check').fetchall() != [('ok',)]:
        raise RecoveryError('SQLite 完整性检查失败。')
    if connection.execute('PRAGMA foreign_key_check').fetchone():
        raise RecoveryError('数据库存在无效关联记录。')
    tables = {r[0] for r in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    if not REQUIRED.issubset(tables):
        raise RecoveryError('备份缺少当前版本所需数据表，请先核实原系统版本，不要覆盖当前数据库。')
    if connection.execute('SELECT user_id FROM wallet_ledger GROUP BY user_id HAVING SUM(delta)<0').fetchone():
        raise RecoveryError('检测到负数钱包余额，请先核查账本。')
    counts, digests = {}, {}
    for name in sorted(REQUIRED | (OPTIONAL & tables)):
        digest = hashlib.sha256()
        count = 0
        # Names come from the constant allowlist, never from backup-controlled SQL.
        for row in connection.execute('SELECT * FROM "' + name + '" ORDER BY rowid'):
            digest.update(json.dumps(row, ensure_ascii=False, separators=(',', ':')).encode())
            digest.update(b'\n')
            count += 1
        counts[name], digests[name] = count, digest.hexdigest()
    return {'counts': counts, 'digests': digests}


def file_hash(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def exclusive_file(path):
    return os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), 'w')


def backup_database(source, destination):
    source, destination = Path(source).resolve(), Path(destination).resolve()
    manifest = Path(str(destination) + '.json')
    key_backup=Path(str(destination)+'.vault-key')
    if destination.exists() or manifest.exists() or key_backup.exists():
        raise RecoveryError('备份目标已存在；请选择新文件名，不会覆盖已有备份。')
    if not destination.parent.is_dir():
        raise RecoveryError('备份目录不存在，请先准备受保护的备份目录。')
    with readonly(source) as src:
        with exclusive_file(destination):
            pass
        key_created=False
        try:
            with sqlite3.connect(destination) as target:
                src.backup(target)
                target.execute('PRAGMA journal_mode=DELETE')
                result = inspect(target)
                key_meta=None
                # The existing key also determines the desktop's pinned public key,
                # even before the first account credential or license is issued.
                existing_key=source.parent/'account-vault.key'
                if existing_key.exists() or existing_key.is_symlink() or result['counts']['account_credentials'] or result['counts'].get('client_licenses',0):
                    sys.path.insert(0,str(ROOT))
                    import account_vault
                    try:key=account_vault.read_key(source.parent)
                    except Exception:raise RecoveryError('含交付资料的数据库需要配套交付密钥，备份未完成。')
                    if target.execute('SELECT 1 FROM account_credentials WHERE key_id!=? LIMIT 1',(account_vault.key_id(key),)).fetchone():raise RecoveryError('交付资料与当前密钥不匹配。')
                    if result['counts'].get('client_licenses',0) and target.execute('SELECT 1 FROM client_licenses WHERE key_id!=? LIMIT 1',(account_vault.key_id(key),)).fetchone():raise RecoveryError('客户端授权与当前密钥不匹配。')
                    key_fd=os.open(key_backup,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600);key_created=True
                    with os.fdopen(key_fd,'wb') as key_stream:key_stream.write(key);key_stream.flush();os.fsync(key_stream.fileno())
                    key_meta={'sha256':hashlib.sha256(key).hexdigest(),'key_id':account_vault.key_id(key)}
            metadata = dict(result, format=1, created_at=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                            sha256=file_hash(destination), bytes=destination.stat().st_size, vault_key=key_meta)
            with exclusive_file(manifest) as stream:
                json.dump(metadata, stream, ensure_ascii=False, indent=2)
                stream.flush()
                os.fsync(stream.fileno())
            return metadata
        except Exception:
            # Only remove the new file exclusively created by this invocation.
            destination.unlink(missing_ok=True)
            if key_created:key_backup.unlink(missing_ok=True)
            raise


def verify_backup(source):
    source = Path(source).resolve()
    manifest = Path(str(source) + '.json')
    if not manifest.is_file():
        raise RecoveryError('缺少同名 .json 校验清单；请使用新版备份工具重新导出。')
    try:
        metadata = json.loads(manifest.read_text())
    except (ValueError, OSError):
        raise RecoveryError('无法读取备份校验清单。')
    if not isinstance(metadata, dict) or metadata.get('format') != 1:
        raise RecoveryError('备份清单版本不受支持。')
    if not source.is_file() or file_hash(source) != metadata.get('sha256'):
        raise RecoveryError('备份文件校验失败，文件可能不完整或已变化。')
    with readonly(source) as connection:
        result = inspect(connection)
    if metadata.get('vault_key') is not None or result['counts']['account_credentials'] or result['counts'].get('client_licenses',0):
        key_backup=Path(str(source)+'.vault-key')
        if not key_backup.is_file() or key_backup.is_symlink() or key_backup.stat().st_mode&0o077:raise RecoveryError('缺少配套交付密钥，或密钥权限不正确。')
        with key_backup.open('rb') as key_stream:key=key_stream.read(33)
        expected_key=metadata.get('vault_key') or {}
        if len(key)!=32 or hashlib.sha256(key).hexdigest()!=expected_key.get('sha256'):raise RecoveryError('配套交付密钥校验失败。')
        with readonly(source) as c:
            if c.execute('SELECT 1 FROM account_credentials WHERE key_id!=? LIMIT 1',(hashlib.sha256(key).hexdigest()[:32],)).fetchone():raise RecoveryError('备份交付资料与密钥不匹配。')
            if result['counts'].get('client_licenses',0) and c.execute('SELECT 1 FROM client_licenses WHERE key_id!=? LIMIT 1',(hashlib.sha256(key).hexdigest()[:32],)).fetchone():raise RecoveryError('备份客户端授权与密钥不匹配。')
    if any(result[key] != metadata.get(key) for key in ('counts', 'digests')):
        raise RecoveryError('备份记录与清单不一致。')
    return result


def restore_database(source, destination_dir):
    source, destination_dir = Path(source).resolve(), Path(destination_dir).resolve()
    expected = verify_backup(source)
    if destination_dir.exists():
        raise RecoveryError('恢复目录已存在；仅支持恢复到新目录，不覆盖正在使用的数据。')
    destination_dir.mkdir(mode=0o700)
    target_path = destination_dir / 'chenglu.sqlite3'
    with exclusive_file(target_path):
        pass
    # A failed restore is left isolated for inspection; it never replaces the source.
    with readonly(source) as src, sqlite3.connect(target_path) as target:
        src.backup(target)
        target.execute('PRAGMA journal_mode=DELETE')
        before = inspect(target)
        if before != expected:
            raise RecoveryError('恢复副本与校验结果不一致，请勿启动该副本。')
        interrupted_jobs=target.execute("SELECT COUNT(*) FROM mailbox_jobs WHERE state IN ('queued','running')").fetchone()[0]
        target.execute("UPDATE mailbox_jobs SET state='interrupted',cancel_requested=1,note='从备份恢复；请核对外部邮箱现状后重新提交' WHERE state IN ('queued','running')")
        if 'account_login_attempts' in expected['counts']:
            target.execute("UPDATE account_login_attempts SET state='cancelled',reason='从备份恢复，原登录请求已失效' WHERE state IN ('waiting_client','connecting','waiting_mail')")
        interrupted_supply=0
        if 'supply_tasks' in expected['counts']:
            interrupted_supply=target.execute("SELECT COUNT(*) FROM supply_tasks WHERE status IN ('waiting_mailbox','queued','running')").fetchone()[0]
            target.execute("UPDATE supply_tasks SET status='needs_action',token_hash='',note='从备份恢复；已停止自动执行，请先核对平台及执行器日志' WHERE status IN ('waiting_mailbox','queued','running')")
        if 'supply_schedules' in expected['counts']:target.execute('UPDATE supply_schedules SET hours=0')
        if 'supply_workers' in expected['counts']:target.execute('DELETE FROM supply_workers')
        target.execute('DELETE FROM sessions')
        if 'email_auth_challenges' in expected['counts']:
            target.execute("UPDATE email_auth_challenges SET state='invalidated' WHERE state IN ('sent','sending')")
        target.commit()
        actual = inspect(target)
    for name in set(expected['digests']) - {'account_login_attempts','sessions','mailbox_jobs','email_auth_challenges','supply_tasks','supply_schedules','supply_workers'}:
        if actual['digests'][name] != expected['digests'][name]:
            raise RecoveryError('恢复后的业务记录不一致，请勿启动该副本。')
    key_meta=json.loads(Path(str(source)+'.json').read_text()).get('vault_key')
    restore_key=key_meta is not None or bool(expected['counts']['account_credentials'] or expected['counts'].get('client_licenses',0))
    if restore_key:
        key=Path(str(source)+'.vault-key').read_bytes()
        key_meta=key_meta or {}
        if len(key)!=32 or hashlib.sha256(key).hexdigest()!=key_meta.get('sha256'):raise RecoveryError('恢复期间配套交付密钥发生变化，请勿启动副本。')
        with os.fdopen(os.open(destination_dir/'account-vault.key',os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600),'wb') as key_stream:key_stream.write(key);key_stream.flush();os.fsync(key_stream.fileno())
    report = {'restored_at': datetime.datetime.now(datetime.timezone.utc).isoformat(),
              'business_records_verified': True, 'invalidated_sessions': expected['counts']['sessions'],
              'counts': actual['counts'], 'interrupted_supply_tasks':interrupted_supply,'interrupted_mailbox_jobs': interrupted_jobs, 'vault_key_restored': restore_key}
    with exclusive_file(destination_dir / 'restore-report.json') as stream:
        json.dump(report, stream, ensure_ascii=False, indent=2)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    backup = commands.add_parser('backup')
    backup.add_argument('--source', type=Path, default=Path(os.environ.get('CHENGLU_DATA_DIR', ROOT / '.data')) / 'chenglu.sqlite3')
    backup.add_argument('--output', type=Path, required=True)
    verify = commands.add_parser('verify');verify.add_argument('--source', type=Path, required=True)
    restore = commands.add_parser('restore');restore.add_argument('--source', type=Path, required=True)
    restore.add_argument('--to', type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == 'backup':
            backup_database(args.source, args.output)
            print('备份及校验清单已生成：' + str(args.output.resolve()))
        elif args.command == 'verify':
            verify_backup(args.source)
            print('备份文件、数据结构、关联关系与账本余额检查通过。')
        else:
            restore_database(args.source, args.to)
            print('已恢复到新目录，业务记录校验通过，旧会话全部失效：' + str(args.to.resolve()))
    except (RecoveryError, OSError, sqlite3.Error) as error:
        print('未完成：' + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
