import importlib.util
import json
from pathlib import Path
import sqlite3
import stat
import tempfile
import unittest
import test_operations as workflows

spec=importlib.util.spec_from_file_location('recovery',Path(__file__).resolve().parents[1]/'scripts/database_admin.py')
recovery=importlib.util.module_from_spec(spec);spec.loader.exec_module(recovery)
app=workflows.app

class Recovery(workflows.ExtendedWorkflow):
    def test_23_restore_preserves_business_and_invalidates_sessions(self):
        a,o=self.renewal_fixture('recovery');r=self.renewal_order(o)
        a=self.inventory_action(a,'renew',order_id=r['id'],expires_on='2091-01-01')
        previous_db=app.DB
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder);backup=root/'snapshot.sqlite3';target=root/'restored'
            meta=recovery.backup_database(app.DB,backup)
            self.assertGreater(meta['counts']['sessions'],0)
            self.assertGreater(meta['counts']['wallet_ledger'],0)
            self.assertGreater(meta['counts']['account_renewals'],0)
            self.assertEqual(stat.S_IMODE(backup.stat().st_mode),0o600)
            recovery.verify_backup(backup)
            report=recovery.restore_database(backup,target)
            self.assertTrue(report['business_records_verified'])
            self.assertEqual(report['counts']['sessions'],0)
            self.assertEqual(stat.S_IMODE(target.stat().st_mode),0o700)
            try:
                app.DB=target/'chenglu.sqlite3'
                self.assertEqual(self.customer.call('/api/orders')[0],401)
                restored=workflows.base.Client(self.base)
                self.assertEqual(restored.call('/api/login',{'email':'customer@example.test','password':'Test-customer-93751'})[0],200)
                mine=next(x for x in restored.call('/api/ops/accounts')[1]['accounts'] if x['id']==a['id'])
                self.assertEqual(mine['expires_at'],a['expires_at'])
                self.assertEqual(mine['renewals'][0]['order_id'],r['id'])
                with sqlite3.connect(previous_db) as c:
                    user_id=c.execute("SELECT id FROM users WHERE email='customer@example.test'").fetchone()[0]
                    balance=c.execute('SELECT SUM(delta) FROM wallet_ledger WHERE user_id=?',(user_id,)).fetchone()[0]
                self.assertEqual(restored.call('/api/ops/wallet')[1]['balance_cents'],balance)
                self.assertTrue(any(x['id']==o['id'] for x in restored.call('/api/orders')[1]['orders']))
            finally:app.DB=previous_db
            self.assertEqual(self.customer.call('/api/orders')[0],200)
            with self.assertRaises(recovery.RecoveryError):recovery.restore_database(backup,target)
            with self.assertRaises(recovery.RecoveryError):recovery.backup_database(app.DB,backup)
    def test_24_rejects_damage_missing_source_and_manifest(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder);backup=root/'snapshot.sqlite3'
            with self.assertRaises(recovery.RecoveryError):recovery.backup_database(root/'missing.sqlite3',backup)
            self.assertFalse((root/'missing.sqlite3').exists());self.assertFalse(backup.exists())
            recovery.backup_database(app.DB,backup)
            with open(backup,'ab') as f:f.write(b'corrupt-trailing-data')
            with self.assertRaises(recovery.RecoveryError):recovery.restore_database(backup,root/'damaged-restore')
            self.assertFalse((root/'damaged-restore').exists())
            Path(str(backup)+'.json').unlink()
            with self.assertRaises(recovery.RecoveryError):recovery.verify_backup(backup)
    def test_25_detects_broken_associations_and_negative_wallet(self):
        with tempfile.TemporaryDirectory() as folder:
            backup=Path(folder)/'snapshot.sqlite3';recovery.backup_database(app.DB,backup)
            with sqlite3.connect(backup) as c:
                c.execute("INSERT INTO wallet_ledger(user_id,delta,kind,reference,created_at) VALUES('missing-user',100,'test','broken',0)")
                with self.assertRaises(recovery.RecoveryError):recovery.inspect(c)
                c.rollback()
                user_id=c.execute("SELECT id FROM users WHERE email='customer@example.test'").fetchone()[0]
                c.execute("INSERT INTO wallet_ledger(user_id,delta,kind,reference,created_at) VALUES(?,-9999999999,'test','negative',0)",(user_id,))
                with self.assertRaises(recovery.RecoveryError):recovery.inspect(c)

if __name__=='__main__':unittest.main(verbosity=2)
