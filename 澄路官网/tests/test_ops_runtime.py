import json,os,sqlite3,tempfile,time,unittest,uuid,zipfile,io
from pathlib import Path
from unittest.mock import patch
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
import test_workflow as base
import ops_runtime as ops
app=base.app
class Runtime(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name);private=self.root/'private';private.mkdir(mode=0o700);ops.exclusive(private/'fixture-secret',b'isolated-not-a-real-secret')
        ops.exclusive(self.root/'key',os.urandom(32));(self.root/'mirror').mkdir(mode=0o700)
        self.config={'database':str(app.DB),'private_dir':str(private),'backup_dir':str(self.root/'backups'),'backup_key_file':str(self.root/'key'),'state_dir':str(self.root/'state'),'mirror_dir':str(self.root/'mirror'),'retain':2,'health_url':self.base+'/healthz'}
    def tearDown(self):self.temp.cleanup()
    def test_empty_inventory_backup_preserves_already_pinned_public_key(self):
        # A website can export its trust pin before selling its first license.
        isolated=self.root/'empty';isolated.mkdir(mode=0o700)
        source=isolated/'chenglu.sqlite3'
        with ops.database_admin.readonly(app.DB) as src,sqlite3.connect(source) as dst:
            src.backup(dst)
            dst.execute('DELETE FROM client_devices')
            dst.execute('DELETE FROM client_renewals')
            dst.execute('DELETE FROM client_licenses')
            dst.execute('DELETE FROM account_credentials')
        import account_vault
        ops.exclusive(isolated/'account-vault.key',account_vault.read_key(app.DATA))
        pinned=app.client_authority.public_key(isolated)
        result=ops.make_backup(dict(self.config,database=str(source)))
        archive=Path(self.config['backup_dir'])/result['archive'];out=self.root/'empty-restored'
        ops.restore_backup(archive,self.root/'key',out)
        self.assertEqual(app.client_authority.public_key(out/'data'),pinned)
        self.assertEqual((out/'data/account-vault.key').stat().st_mode&0o777,0o600)
        report=json.loads((out/'data/restore-report.json').read_text())
        self.assertTrue(report['vault_key_restored'])
        self.assertEqual(report['counts']['client_licenses'],0)
        self.assertEqual(report['counts']['account_credentials'],0)
        snapshot=self.root/'empty-snapshot.sqlite3'
        ops.database_admin.backup_database(source,snapshot)
        Path(str(snapshot)+'.vault-key').unlink()
        with self.assertRaises(ops.database_admin.RecoveryError):
            ops.database_admin.restore_database(snapshot,self.root/'missing-pin-key')
        self.assertFalse((self.root/'missing-pin-key').exists())
    def test_encrypted_backup_restore_preserves_authority_and_never_starts_service(self):
        with app.connect() as c:
            admin=c.execute("SELECT * FROM users WHERE role='admin'").fetchone();owner=c.execute("SELECT id FROM users WHERE role='customer' LIMIT 1").fetchone()[0];ident='ops_'+uuid.uuid4().hex
            c.execute('INSERT INTO orders(id,user_id,products,notes,status,amount_cents,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?)',(ident,owner,json.dumps([{'id':'chenglu','sku':'software-lifetime','name':'fixture'}]),'','paid',100,int(time.time()),int(time.time())))
            class H:
                @staticmethod
                def event_audit(*args):pass
            with patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'1'}):app.client_authority.issue(c,admin,{'order_id':ident,'confirmed':True},app.DATA,H())
        result=ops.make_backup(self.config);source=Path(self.config['backup_dir'])/result['archive'];raw=source.read_bytes()
        self.assertTrue(result['mirrored']);self.assertNotIn(b'isolated-not-a-real-secret',raw);self.assertNotIn(b'SQLite format',raw)
        output=self.root/'restore';restored=ops.restore_backup(source,self.root/'key',output);self.assertFalse(restored['started']);self.assertTrue(restored['database_verified'])
        self.assertEqual((output/'private/fixture-secret').read_bytes(),b'isolated-not-a-real-secret');self.assertEqual(app.client_authority.public_key(output/'data'),app.client_authority.public_key(app.DATA))
        with sqlite3.connect(output/'data/chenglu.sqlite3') as c:self.assertEqual(c.execute('SELECT COUNT(*) FROM sessions').fetchone()[0],0)
        with self.assertRaises(ops.OpsRuntimeError):ops.restore_backup(source,self.root/'key',output)
    def test_wrong_key_tamper_and_plaintext_path_injection_rejected(self):
        result=ops.make_backup(self.config);source=Path(self.config['backup_dir'])/result['archive'];ops.exclusive(self.root/'wrong',os.urandom(32))
        with self.assertRaises(ops.OpsRuntimeError):ops.restore_backup(source,self.root/'wrong',self.root/'bad')
        value=bytearray(source.read_bytes());value[-1]^=1;ops.exclusive(self.root/'tampered',value)
        with self.assertRaises(ops.OpsRuntimeError):ops.restore_backup(self.root/'tampered',self.root/'key',self.root/'bad')
        stream=io.BytesIO()
        with zipfile.ZipFile(stream,'w') as z:z.writestr('../escape',b'bad')
        nonce=os.urandom(12);ops.exclusive(self.root/'traversal',ops.MAGIC+nonce+AESGCM(ops.key(self.root/'key')).encrypt(nonce,stream.getvalue(),ops.MAGIC))
        with self.assertRaises(ops.OpsRuntimeError):ops.restore_backup(self.root/'traversal',self.root/'key',self.root/'bad')
        self.assertFalse((self.root/'escape').exists());self.assertFalse((self.root/'bad').exists())
    def test_symlink_public_secret_and_key_inside_archive_directory_rejected(self):
        f=self.root/'private/link';f.symlink_to(self.root/'key')
        with self.assertRaises(ops.OpsRuntimeError):ops.make_backup(self.config)
        f.unlink();(self.root/'private/fixture-secret').chmod(0o644)
        with self.assertRaises(ops.OpsRuntimeError):ops.make_backup(self.config)
        (self.root/'private/fixture-secret').chmod(0o600);ops.exclusive(self.root/'private/key',os.urandom(32))
        with self.assertRaises(ops.OpsRuntimeError):ops.make_backup(dict(self.config,backup_key_file=str(self.root/'private/key')))
    def test_retention_only_removes_owned_archive_names_and_keeps_remote_copies(self):
        folder=Path(self.config['backup_dir']);folder.mkdir(mode=0o700);ops.exclusive(folder/'chenglu-user-file.clbackup',b'preserve')
        for _ in range(3):ops.make_backup(self.config)
        self.assertEqual(len(list(folder.glob('*.clbackup'))),3);self.assertEqual(len(list((self.root/'mirror').glob('*.clbackup'))),3)
        self.assertEqual((folder/'chenglu-user-file.clbackup').read_bytes(),b'preserve')
    def test_real_health_and_backup_probe_does_not_claim_real_line_or_certificate(self):
        ops.make_backup(self.config)
        self.assertFalse(ops.probes(self.config)['website']) # Missing mail worker must fail health.
        worker=app.mailbox_jobs.Worker(app.connect,app.DATA);self.server.mailbox_worker=worker;worker.start()
        try:result=ops.probes(self.config)
        finally:worker.stop();self.server.mailbox_worker=None
        self.assertTrue(result['website']);self.assertTrue(result['backup_fresh']);self.assertTrue(result['backup_mirror']);self.assertFalse(result['certificate']);self.assertFalse(result['line_probe_configured'])
        for p in (self.root/'mirror').glob('*.clbackup'):p.unlink()
        self.assertFalse(ops.probes(self.config)['backup_mirror'])
    def test_alert_state_transition_dedup_and_unsent_queue(self):
        with patch.object(ops,'probes',return_value={'website':False}):
            first=ops.check(self.config);second=ops.check(self.config)
        self.assertEqual(first['new_events'],1);self.assertEqual(second['new_events'],0);self.assertFalse(first['external_messages_sent'])
        with patch.object(ops,'probes',return_value={'website':True}):self.assertEqual(ops.check(self.config)['new_events'],1)
        events=list((self.root/'state/alerts').glob('*.json'));self.assertEqual(len(events),2);self.assertEqual(list((self.root/'state/alerts').glob('*.sent')),[])
    def test_mutual_exclusion_and_missing_database_does_not_create_one(self):
        with ops.lock(self.root/'lock'):
            with self.assertRaises(BlockingIOError):
                with ops.lock(self.root/'lock'):pass
        with self.assertRaises(ops.OpsRuntimeError):ops.reconcile(dict(self.config,database=str(self.root/'absent.sqlite3')))
        self.assertFalse((self.root/'absent.sqlite3').exists())
if __name__=='__main__':unittest.main()
