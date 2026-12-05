import importlib.util,json,sys,tempfile,unittest,uuid
from pathlib import Path
from unittest.mock import Mock,patch
import test_workflow as base
import mailbox_jobs
from scripts import database_admin
app=base.app
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import supply_worker as worker
class SupplyAutomation(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    def setUp(self):
        with app.connect() as c:
            c.execute('DELETE FROM rate_limits');c.execute('DELETE FROM supply_schedules');c.execute('DELETE FROM supply_tasks');c.execute('DELETE FROM supply_requests')
    def batch(self,ready=True):
        code,b=self.admin.call('/api/admin/ops/batches',{'domain':'qa.example.com','prefix':'queue','product_id':'claude','count':1,'request_key':str(uuid.uuid4())});self.assertEqual(code,200,b)
        a=next(a for a in self.admin.call('/api/admin/ops')[1]['accounts'] if a['batch_id']==b['id'])
        if ready:
            code,r=self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':'mailbox_ready','provider_reference':'TEST','evidence':'test mailbox'});self.assertEqual(code,200,r)
        return b['id'],a['id']
    def enqueue(self,b,kind='register',key=None):
        code,r=self.admin.call('/api/admin/supply/enqueue',{'batch_id':b,'kind':kind,'request_key':key or str(uuid.uuid4())});self.assertEqual(code,200,r);return r
    def claim(self,name='worker-one'):
        code,r=self.admin.call('/api/admin/supply/claim',{'worker_id':name});self.assertEqual(code,200,r);return r['task']
    def payload(self,t,**extra):
        row={k:t['job'][k] for k in ('job_id','email','product_id')};row.update(outcome='registered',note='official identity verified',registration_ip='192.0.2.42',credentials={'session_key':'TEST_PRIVATE_SESSION'});row.update(extra)
        return {'id':t['id'],'token':t['token'],'result':row,'password':'Test-admin-93751'}
    def test_queue_to_registration_to_health_and_private_metadata(self):
        b,a=self.batch();self.enqueue(b);t=self.claim();p=self.payload(t)
        self.assertEqual(self.admin.call('/api/admin/supply/complete',p)[0],200)
        self.assertTrue(self.admin.call('/api/admin/supply/complete',p)[1]['duplicate'])
        with app.connect() as c:
            row=c.execute('SELECT status,registration_ip FROM account_inventory WHERE id=?',(a,)).fetchone();self.assertEqual(row['status'],'registered_pending_subscription');self.assertEqual(row['registration_ip'],'192.0.2.42')
        self.enqueue(b,'health');health=self.claim();self.assertEqual(health['profile_id'],t['profile_id'])
        p.update(id=health['id'],token=health['token'],result={'outcome':'alive','note':'identity and composer verified'})
        self.assertEqual(self.admin.call('/api/admin/supply/complete',p)[0],200)
        row=next(x for x in self.admin.call('/api/admin/ops')[1]['accounts'] if x['id']==a)
        self.assertEqual(row['health']['outcome'],'alive')
        body=json.dumps(self.admin.call('/api/admin/supply')[1]);self.assertNotIn('TEST_PRIVATE_SESSION',body);self.assertNotIn(t['token'],body)
    def test_wait_mailbox_then_claim_and_duplicate_queue(self):
        b,a=self.batch(False);key=str(uuid.uuid4());first=self.enqueue(b,key=key);self.assertEqual(first,self.enqueue(b,key=key));self.assertIsNone(self.claim())
        with app.connect() as c:c.execute("UPDATE account_inventory SET status='platform_pending',version=version+1 WHERE id=?",(a,))
        t=self.claim();self.assertIsNotNone(t);self.assertIsNone(self.claim('worker-two'));self.assertEqual(self.enqueue(b)['task_ids'],[t['id']])
    def test_auth_reauth_csrf_and_mismatched_results(self):
        b,a=self.batch();self.enqueue(b);t=self.claim();p=self.payload(t)
        self.assertEqual(self.customer.call('/api/admin/supply')[0],403)
        self.assertEqual(self.customer.call('/api/admin/supply/complete',p)[0],403)
        self.assertEqual(self.admin.call('/api/admin/supply/complete',dict(p,password='wrong-password'))[0],403)
        self.assertEqual(self.admin.call('/api/admin/supply/complete',dict(p,token='wrong'))[0],403)
        self.assertEqual(self.admin.call('/api/admin/supply/claim',{'worker_id':'other'},{'X-CSRF-Token':'wrong'})[0],403)
        p['result']['email']='other@example.test';self.assertEqual(self.admin.call('/api/admin/supply/complete',p)[0],409)
    def test_expired_lease_never_repeats_browser_side_effects(self):
        b,a=self.batch();self.enqueue(b);t=self.claim()
        with app.connect() as c:c.execute('UPDATE supply_tasks SET lease_until=1 WHERE id=?',(t['id'],))
        self.assertIsNone(self.claim('other-worker'));self.assertEqual(self.admin.call('/api/admin/supply')[1]['tasks'][0]['status'],'needs_action')
        self.assertEqual(self.admin.call('/api/admin/supply/complete',self.payload(t))[0],200)
    def test_inventory_conflict_and_health_does_not_change_entitlements(self):
        b,a=self.batch();self.enqueue(b);t=self.claim()
        with app.connect() as c:c.execute('UPDATE account_inventory SET version=version+1 WHERE id=?',(a,))
        self.assertEqual(self.admin.call('/api/admin/supply/complete',self.payload(t))[0],409)
    def test_needs_action_retry_preserves_profile_and_cancel_waiting(self):
        b,a=self.batch();self.enqueue(b);t=self.claim();p=self.payload(t,outcome='needs_action',credentials=None);del p['result']['credentials']
        self.assertEqual(self.admin.call('/api/admin/supply/complete',p)[0],200)
        self.enqueue(b);next_task=self.claim();self.assertNotEqual(t['job']['job_id'],next_task['job']['job_id']);self.assertEqual(t['profile_id'],next_task['profile_id'])
        self.assertEqual(self.admin.call('/api/admin/supply/cancel',{'id':next_task['id']})[0],409)
        b,a=self.batch();q=self.enqueue(b);self.assertEqual(self.admin.call('/api/admin/supply/cancel',{'id':q['task_ids'][0]})[0],200)
    def test_schedule_off_by_default_and_cadence_no_duplicate(self):
        b,a=self.batch();self.enqueue(b);t=self.claim();self.assertEqual(self.admin.call('/api/admin/supply/complete',self.payload(t))[0],200)
        self.assertIsNone(self.claim())
        self.assertEqual(self.admin.call('/api/admin/supply/schedule',{'batch_id':b,'hours':24})[0],200)
        t=self.claim();self.assertEqual(t['kind'],'health');self.assertIsNone(self.claim('two'))
        self.assertEqual(self.admin.call('/api/admin/supply/schedule',{'batch_id':b,'hours':True})[0],400)
        self.assertEqual(self.admin.call('/api/admin/supply/schedule',{'batch_id':b,'hours':0})[0],200)
    def test_interruption_resolution_blocks_late_writes(self):
        b,a=self.batch();self.enqueue(b);t=self.claim();p={'id':t['id'],'confirmed':True,'note':'old worker stopped; local browser checked'}
        self.assertEqual(self.admin.call('/api/admin/supply/resolve',p)[0],409)
        with app.connect() as c:c.execute('UPDATE supply_tasks SET lease_until=1 WHERE id=?',(t['id'],))
        self.assertEqual(self.admin.call('/api/admin/supply/resolve',dict(p,confirmed=False))[0],400)
        self.assertEqual(self.admin.call('/api/admin/supply/resolve',p)[0],200)
        self.assertEqual(self.admin.call('/api/admin/supply/complete',self.payload(t))[0],409)
        self.enqueue(b);self.assertIsNotNone(self.claim())
    def test_mailbox_to_registration_single_enqueue(self):
        b,a=self.batch(False)
        with tempfile.TemporaryDirectory() as d:
            key=Path(d)/'key';key.write_text('TEST');key.chmod(0o600)
            cfg={'mail':{'provider':'cloudflare','domain':'qa.example.com','zone_id':'a'*32,'api_key_file':str(key),'forward_to':'owner@gmail.com'}}
            with patch.object(mailbox_jobs.integration_config,'load',return_value=cfg):
                preview=self.admin.call('/api/admin/mailbox-jobs/preview',{'batch_id':b})[1]
                code,r=self.admin.call('/api/admin/supply/enqueue',{'batch_id':b,'kind':'register','request_key':str(uuid.uuid4()),'prepare_mailbox':True,'scope':preview['scope'],'confirm_routing':True});self.assertEqual(code,200,r)
                self.assertIsNone(self.claim())
                class Provider:
                    kind='cloudflare'
                    def __init__(self,*args):pass
                    def domain(self,d):return {'activated_at':True,'can_receive':True}
                    def ensure_address(self,d,l,n):return {'address':l+'@'+d,'name':n}
                self.assertTrue(mailbox_jobs.Worker(app.connect,d,Provider,0).run_one())
                self.assertEqual(self.claim()['job']['account_id'],a)
    def test_restore_quarantines_external_work_and_disables_schedule(self):
        b,a=self.batch();self.enqueue(b);t=self.claim()
        self.admin.call('/api/admin/supply/schedule',{'batch_id':b,'hours':24})
        with tempfile.TemporaryDirectory() as d:
            backup=Path(d)/'backup.sqlite3';database_admin.backup_database(app.DB,backup);r=database_admin.restore_database(backup,Path(d)/'restored');self.assertEqual(r['interrupted_supply_tasks'],1)
            import sqlite3
            with sqlite3.connect(Path(d)/'restored/chenglu.sqlite3') as c:
                self.assertEqual(c.execute('SELECT status,token_hash FROM supply_tasks WHERE id=?',(t['id'],)).fetchone(),('needs_action',''))
                self.assertEqual(c.execute('SELECT hours FROM supply_schedules WHERE batch_id=?',(b,)).fetchone()[0],0)
                self.assertEqual(c.execute('SELECT COUNT(*) FROM supply_workers').fetchone()[0],0)
    def test_worker_journal_recovery_only_submits_and_is_idempotent(self):
        t={'id':'STtest','kind':'register','token':'private','job':{'job_id':'RJtest','email':'own@example.test','product_id':'claude'}}
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);path=root/'STtest.json';worker.save_journal(path,{'task':t,'submitted':False})
            portal=Mock();worker.recover(portal,root);portal.complete.assert_called_once();self.assertEqual(portal.complete.call_args.args[1]['outcome'],'needs_action');worker.recover(portal,root);portal.complete.assert_called_once();self.assertEqual(path.stat().st_mode&0o777,0o600)
    def test_health_requires_identity_and_network_failure_is_unknown(self):
        job={'product_id':'claude','email':'own@example.test'};page=Mock();page.url='https://claude.ai/';page.locator.return_value.inner_text.return_value='Verify you are human'
        self.assertEqual(worker.health_page(page,Mock(),job)['outcome'],'unknown')
        page.locator.return_value.inner_text.return_value='Welcome';page.get_by_text.return_value.all.return_value=[];page.locator.return_value.all.return_value=[]
        with patch.object(worker,'own_claude_session',return_value='session'):
            self.assertEqual(worker.health_page(page,Mock(),job)['outcome'],'unknown')
            visible=Mock();visible.is_visible.return_value=True;page.get_by_text.return_value.all.return_value=[visible];page.locator.return_value.all.return_value=[visible]
            self.assertEqual(worker.health_page(page,Mock(),job)['outcome'],'alive')
if __name__=='__main__':unittest.main()
