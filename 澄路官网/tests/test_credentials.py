import json,os,sqlite3,tempfile,time,unittest
from pathlib import Path
import test_mailbox_jobs as base
from test_workflow import app,Client
from test_recovery import recovery
import account_vault
from unittest.mock import patch
from operations import OpsError

class Credentials(base.MailboxJobs):
    def setUp(self):
        with app.connect() as c:c.execute("DELETE FROM rate_limits WHERE key LIKE 'vault-auth:%' OR key LIKE 'orders:%'")
    def store(self,a,version=0,platform='TEST-PLATFORM-SECRET',mailbox='TEST-MAILBOX-SECRET'):
        data={'id':a['id'],'version':version,'platform_password':platform,'mailbox_password':mailbox,'instructions':'测试交付说明','confirmed':True,'password':'Test-admin-93751'}
        code,r=self.admin.call('/api/admin/accounts/credentials',data);self.assertEqual(code,200,r);return r,data
    def reveal(self,a,client=None):
        return (client or self.customer).call('/api/ops/accounts/credentials',{'id':a['id'],'password':'Test-customer-93751'})
    def test_46_encrypted_save_no_list_or_audit_disclosure(self):
        a,o=self.ready_account('vault46');r,data=self.store(a)
        self.assertEqual(r['credentials']['version'],1)
        with app.connect() as c:
            row=dict(c.execute('SELECT * FROM account_credentials WHERE account_id=?',(a['id'],)).fetchone())
            self.assertNotIn(data['platform_password'],json.dumps(row));self.assertNotIn(data['mailbox_password'],json.dumps(row))
            self.assertNotIn(data['platform_password'],json.dumps([tuple(x) for x in c.execute('SELECT * FROM audit')]))
        for path in ('/api/ops/accounts','/api/orders'):
            body=self.customer.call(path)[1];self.assertNotIn(data['platform_password'],json.dumps(body));self.assertNotIn('encrypted',json.dumps(body))
        self.assertEqual(self.customer.call('/api/admin/accounts/credentials',data)[0],403)
        self.assertEqual(self.admin.call('/api/admin/accounts/credentials',data)[0],409)
    def test_47_ownership_reauth_and_grant_isolation(self):
        a,o=self.ready_account('vault47');self.store(a)
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials',{'id':a['id'],'password':'wrong-password'})[0],403)
        self.assertEqual(self.other.call('/api/ops/accounts/credentials',{'id':a['id'],'password':'Test-other-93751'})[0],404)
        status,result=self.reveal(a);self.assertEqual(status,200,result);self.assertEqual(result['platform_password'],'TEST-PLATFORM-SECRET')
        grant={'view_token':result['view_token']}
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials/status',grant)[0],200)
        self.assertEqual(self.other.call('/api/ops/accounts/credentials/status',grant)[0],403)
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials/hide',grant)[0],200)
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials/status',grant)[0],403)
    def test_48_update_and_refund_invalidate_current_view(self):
        a,o=self.ready_account('vault48');self.store(a);status,r=self.reveal(a);self.assertEqual(status,200,r)
        old={'view_token':r['view_token']};self.store(a,version=1,platform='TEST-NEW-SECRET')
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials/status',old)[0],403)
        status,r=self.reveal(a);self.assertEqual(r['platform_password'],'TEST-NEW-SECRET')
        o=self.action(self.customer,o,'request_refund',reason='测试撤销查看')
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials/status',{'view_token':r['view_token']})[0],403)
        self.assertEqual(self.reveal(a)[0],403)
    def test_49_ciphertext_binding_and_key_permissions(self):
        a,o=self.ready_account('vault49');self.store(a)
        with app.connect() as c:
            row=dict(c.execute('SELECT * FROM account_credentials WHERE account_id=?',(a['id'],)).fetchone())
            c.execute('UPDATE account_credentials SET version=version+1 WHERE account_id=?',(a['id'],))
        self.assertEqual(self.reveal(a)[0],503)
        with app.connect() as c:c.execute('UPDATE account_credentials SET version=? WHERE account_id=?',(row['version'],a['id']))
        key=account_vault.key_file(app.DB.parent)
        try:
            key.chmod(0o644);self.assertEqual(self.reveal(a)[0],503)
        finally:key.chmod(0o600)
        self.assertEqual(self.reveal(a)[0],200)
    def test_50_backup_restore_preserves_decryption(self):
        a,o=self.ready_account('vault50');self.store(a);original=app.DB
        with tempfile.TemporaryDirectory() as d:
            backup=Path(d)/'backup.sqlite3';target=Path(d)/'restored'
            metadata=recovery.backup_database(app.DB,backup);self.assertTrue(metadata['vault_key'])
            self.assertTrue(Path(str(backup)+'.vault-key').is_file())
            self.assertNotIn(b'TEST-PLATFORM-SECRET',backup.read_bytes())
            report=recovery.restore_database(backup,target);self.assertTrue(report['vault_key_restored'])
            try:
                app.DB=target/'chenglu.sqlite3';customer=Client(self.base)
                self.assertEqual(customer.call('/api/login',{'email':'customer@example.test','password':'Test-customer-93751'})[0],200)
                status,r=self.reveal(a,customer);self.assertEqual(status,200,r);self.assertEqual(r['mailbox_password'],'TEST-MAILBOX-SECRET')
            finally:app.DB=original
    def test_51_missing_key_never_silently_regenerates(self):
        a,o=self.ready_account('vault51');self.store(a);key=account_vault.key_file(app.DB.parent);saved=key.with_suffix('.held')
        key.rename(saved)
        try:
            with app.connect() as c:
                with self.assertRaises(OpsError):account_vault.initialize(c,app.DB.parent)
            self.assertFalse(key.exists());self.assertEqual(self.reveal(a)[0],503)
        finally:saved.rename(key)
    def test_52_new_view_invalidates_old_and_expiry(self):
        a,o=self.ready_account('vault52');self.store(a);_,first=self.reveal(a);_,second=self.reveal(a)
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials/status',{'view_token':first['view_token']})[0],403)
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(int(time.time())-1,a['id']))
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials/status',{'view_token':second['view_token']})[0],403)
        self.assertEqual(self.reveal(a)[0],403)
    def test_53_bad_reauth_attempts_are_rate_limited(self):
        for _ in range(10):self.assertEqual(self.customer.call('/api/ops/accounts/credentials',{'id':'none','password':'wrong-password'})[0],403)
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials',{'id':'none','password':'wrong-password'})[0],429)
    def test_54_backup_rejects_missing_or_changed_companion_key(self):
        with tempfile.TemporaryDirectory() as d:
            backup=Path(d)/'backup.sqlite3';recovery.backup_database(app.DB,backup);key=Path(str(backup)+'.vault-key')
            original=key.read_bytes();key.write_bytes(b'x'*32)
            with self.assertRaises(recovery.RecoveryError):recovery.verify_backup(backup)
            key.write_bytes(original);recovery.verify_backup(backup);key.unlink()
            with self.assertRaises(recovery.RecoveryError):recovery.restore_database(backup,Path(d)/'restored')
            self.assertFalse((Path(d)/'restored').exists())
    def test_55_view_timeout_and_logout_revoke_access(self):
        a,o=self.ready_account('vault55');self.store(a)
        customer=Client(self.base)
        self.assertEqual(customer.call('/api/login',{'email':'customer@example.test','password':'Test-customer-93751'})[0],200)
        code,r=self.reveal(a,customer);self.assertEqual(code,200,r)
        with patch.object(account_vault.time,'monotonic',return_value=time.monotonic()+61):
            self.assertEqual(customer.call('/api/ops/accounts/credentials/status',{'view_token':r['view_token']})[0],403)
        code,r=self.reveal(a,customer);self.assertEqual(code,200,r)
        self.assertEqual(customer.call('/api/logout',{})[0],200)
        self.assertEqual(customer.call('/api/ops/accounts/credentials/status',{'view_token':r['view_token']})[0],401)
        self.assertEqual(self.reveal(a,customer)[0],401)

if __name__=='__main__':unittest.main(verbosity=2)
