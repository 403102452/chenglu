#!/usr/bin/env python3
"""Backup/restore, expiry queue and health checks. Sending alerts requires --send."""
import argparse,json,os,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import ops_runtime as ops

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('command',choices=('backup','check','reconcile','restore','init-key'))
    p.add_argument('--config',type=Path);p.add_argument('--key',type=Path);p.add_argument('--source',type=Path);p.add_argument('--to',type=Path);p.add_argument('--send',action='store_true');a=p.parse_args()
    try:
        if a.command=='init-key':
            if not a.key:p.error('init-key requires --key')
            ops.exclusive(a.key,os.urandom(32));result={'created':True,'store_separately':True}
        elif a.command=='restore':
            if not a.source or not a.key or not a.to:p.error('restore requires --source, --key and --to')
            result=ops.restore_backup(a.source,a.key,a.to)
        else:
            if not a.config:p.error('--config required')
            config=json.loads(ops.private_bytes(a.config,65536))
            with ops.lock(config['state_dir']):
                result=ops.make_backup(config) if a.command=='backup' else ops.reconcile(config) if a.command=='reconcile' else ops.check(config,a.send)
        print(json.dumps(result,ensure_ascii=False))
        return 2 if a.command=='check' and not all(result['checks'].values()) else 0
    except Exception as e:
        # Do not dump configuration, credentials or exception request URLs into logs.
        print('运行未完成：'+(str(e) if isinstance(e,(ops.OpsRuntimeError,ops.database_admin.RecoveryError)) else type(e).__name__),file=sys.stderr);return 1
if __name__=='__main__':raise SystemExit(main())
