import json,tempfile,threading,unittest
from pathlib import Path
from unittest.mock import patch
import test_account_access as base
from test_workflow import app
from test_recovery import recovery
import mailbox_jobs
from scripts.provision_mailboxes import ProviderError

class MailboxJobs(base.AccountAccess):
    def config(self,root):
        p=Path(root)/'key';p.write_text('fake-provider-key');p.chmod(0o600)
        return {'mail':{'provider':'migadu','domain':'qa.example.com','user':'owner@example.test','api_key_file':str(p),'recovery_email':'owner@example.test'}}
    def enqueue(self,batch,key):
        code,p=self.admin.call('/api/admin/mailbox-jobs/preview',{'batch_id':batch});self.assertEqual(code,200,p)
        data={'batch_id':batch,'request_key':key,'scope':p['scope'],'send_invitations':True}
        code,r=self.admin.call('/api/admin/mailbox-jobs/start',data);self.assertEqual(code,200,r);return r['job'],data
    def test_39_queue_permissions_idempotency_and_progress(self):
        with tempfile.TemporaryDirectory() as d,patch.object(mailbox_jobs.integration_config,'load',return_value=self.config(d)):
            batch,rows=self.batch('queue39');self.assertEqual(self.customer.call('/api/admin/mailbox-jobs')[0],403)
            job,data=self.enqueue(batch,'queue39-request')
            self.assertEqual(self.admin.call('/api/admin/mailbox-jobs/start',data)[1]['job']['id'],job['id'])
            self.assertEqual(self.admin.call('/api/admin/mailbox-jobs/start',dict(data,request_key='queue39-duplicate'))[1]['job']['id'],job['id'])
            calls=[]
            class Fake:
                def __init__(self,*args):pass
                def domain(self,d):return {'activated_at':True,'can_receive':True}
                def mailbox(self,d,l):return None
                def create(self,d,l,n,r):calls.append(l);return {'address':l+'@'+d,'name':n}
            worker=mailbox_jobs.Worker(app.connect,d,Fake,0);self.assertTrue(worker.run_one())
            actual=self.admin.call('/api/admin/mailbox-jobs')[1]['mailbox_jobs'][0]
            self.assertEqual(actual['state'],'completed');self.assertEqual(actual['processed'],2);self.assertEqual(len(calls),2)
            self.assertNotIn('fake-provider-key',json.dumps(actual));self.assertFalse(worker.run_one())
    def test_40_uncertain_creation_reconcile_without_duplicate(self):
        with tempfile.TemporaryDirectory() as d,patch.object(mailbox_jobs.integration_config,'load',return_value=self.config(d)):
            batch,rows=self.batch('queue40');job,_=self.enqueue(batch,'queue40-first');created={};calls=[]
            class Fake:
                def __init__(self,*args):pass
                def domain(self,d):return {'activated_at':True,'can_receive':True}
                def mailbox(self,d,l):return created.get(l)
                def create(self,d,l,n,r):
                    calls.append(l);created[l]={'address':l+'@'+d,'name':n}
                    if len(calls)==1:raise ProviderError('请求超时，需核对')
                    return created[l]
            worker=mailbox_jobs.Worker(app.connect,d,Fake,0);worker.run_one()
            self.assertEqual(self.admin.call('/api/admin/mailbox-jobs')[1]['mailbox_jobs'][0]['state'],'needs_review')
            self.enqueue(batch,'queue40-retry');worker.run_one()
            self.assertEqual(len(calls),2);self.assertEqual(len(set(calls)),2)
            self.assertEqual(self.admin.call('/api/admin/mailbox-jobs')[1]['mailbox_jobs'][0]['state'],'completed')
    def test_41_stop_during_request_and_resume_remaining(self):
        with tempfile.TemporaryDirectory() as d,patch.object(mailbox_jobs.integration_config,'load',return_value=self.config(d)):
            batch,rows=self.batch('queue41');job,_=self.enqueue(batch,'queue41-first')
            class Fake:
                def __init__(self,*args):pass
                def domain(self,d):return {'activated_at':True,'can_receive':True}
                def mailbox(self,d,l):return None
                def create(inner,d,l,n,r):
                    self.assertEqual(self.admin.call('/api/admin/mailbox-jobs/cancel',{'id':job['id']})[0],200)
                    return {'address':l+'@'+d,'name':n}
            mailbox_jobs.Worker(app.connect,d,Fake,0).run_one()
            actual=self.admin.call('/api/admin/mailbox-jobs')[1]['mailbox_jobs'][0]
            self.assertEqual(actual['state'],'cancelled');self.assertEqual(actual['processed'],1)
            self.assertEqual(self.admin.call('/api/admin/mailbox-jobs/preview',{'batch_id':batch})[1]['pending'],1)
    def test_42_changed_configuration_queued_cancel_and_restart(self):
        with tempfile.TemporaryDirectory() as d:
            cfg=self.config(d)
            with patch.object(mailbox_jobs.integration_config,'load',return_value=cfg):
                batch,_=self.batch('queue42');job,data=self.enqueue(batch,'queue42-first')
                cfg['mail']['recovery_email']='new-owner@example.test'
                worker=mailbox_jobs.Worker(app.connect,d,lambda *args:self.fail('must not call provider'),0);worker.run_one()
                self.assertEqual(self.admin.call('/api/admin/mailbox-jobs')[1]['mailbox_jobs'][0]['state'],'needs_review')
                job,_=self.enqueue(batch,'queue42-again');self.admin.call('/api/admin/mailbox-jobs/cancel',{'id':job['id']});self.assertFalse(worker.run_one())
                job,_=self.enqueue(batch,'queue42-restart')
                with app.connect() as c:c.execute("UPDATE mailbox_jobs SET state='running' WHERE id=?",(job['id'],))
                worker.recover();self.assertFalse(worker.run_one())
                self.assertEqual(self.admin.call('/api/admin/mailbox-jobs')[1]['mailbox_jobs'][0]['state'],'interrupted')
    def test_43_restore_never_replays_external_jobs(self):
        with tempfile.TemporaryDirectory() as d,patch.object(mailbox_jobs.integration_config,'load',return_value=self.config(d)):
            batch,_=self.batch('queue43');job,_=self.enqueue(batch,'queue43-backup')
            backup=Path(d)/'backup.sqlite3';recovery.backup_database(app.DB,backup);report=recovery.restore_database(backup,Path(d)/'restored')
            self.assertEqual(report['interrupted_mailbox_jobs'],1)
            import sqlite3
            with sqlite3.connect(Path(d)/'restored/chenglu.sqlite3') as c:self.assertEqual(c.execute('SELECT state FROM mailbox_jobs WHERE id=?',(job['id'],)).fetchone()[0],'interrupted')
            self.admin.call('/api/admin/mailbox-jobs/cancel',{'id':job['id']})
    def test_44_single_worker_lock(self):
        with tempfile.TemporaryDirectory() as d:
            first=mailbox_jobs.Worker(app.connect,d);second=mailbox_jobs.Worker(app.connect,d)
            try:
                self.assertTrue(first.start());self.assertFalse(second.start())
            finally:first.stop();second.stop()

    def test_45_http_queue_runs_in_background(self):
        import time
        with tempfile.TemporaryDirectory() as d,patch.object(mailbox_jobs.integration_config,'load',return_value=self.config(d)):
            batch,_=self.batch('queue45')
            class Fake:
                def __init__(self,*args):pass
                def domain(self,d):return {'activated_at':True,'can_receive':True}
                def mailbox(self,d,l):return None
                def create(self,d,l,n,r):return {'address':l+'@'+d,'name':n}
            worker=mailbox_jobs.Worker(app.connect,d,Fake,0);self.server.mailbox_worker=worker
            try:
                self.assertTrue(worker.start())
                job,_=self.enqueue(batch,'queue45-background')
                deadline=time.monotonic()+4
                while time.monotonic()<deadline:
                    status=self.admin.call('/api/admin/mailbox-jobs')[1]
                    actual=next(j for j in status['mailbox_jobs'] if j['id']==job['id'])
                    if actual['state']=='completed':break
                    worker.stop_event.wait(0.05)
                self.assertTrue(status['worker_running']);self.assertEqual(actual['state'],'completed');self.assertEqual(actual['processed'],2)
            finally:
                worker.stop();del self.server.mailbox_worker

if __name__=='__main__':unittest.main(verbosity=2)
