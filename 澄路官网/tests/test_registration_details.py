import json,unittest
from unittest.mock import patch
import test_credentials as base
from test_workflow import app

class RegistrationDetails(base.Credentials):
    def setUp(self):
        super().setUp()
        with app.connect() as c:c.execute("DELETE FROM rate_limits WHERE key LIKE 'topups:%'")
    def registration_payload(self,key):
        batch,rows=self.batch(key)
        a=self.inventory_action(rows[0],'mailbox_ready',provider_reference='TEST-MAIL')
        code,r=self.admin.call('/api/admin/registration/export',{'batch_id':batch})
        self.assertEqual(code,200,r)
        job=r['jobs'][0]
        job.update(outcome='registered',note='测试注册报告，权益未验收',registration_ip='192.0.2.45',registered_at='2026-12-02T03:25:31+08:00',credentials={'session_key':'TEST_SESSION_NOT_REAL','pickup_url':'https://mail.example.test/api/receive?key=TEST_MAIL_NOT_REAL'})
        return a,{'format':1,'results':[job],'password':'Test-admin-93751','credentials_confirmed':True}

    def test_56_import_metadata_and_encrypted_secrets(self):
        a,p=self.registration_payload('details56')
        with patch('urllib.request.urlopen',side_effect=AssertionError('No external link access')):
            # HTTP client uses its opener, not this module-level function.
            code,r=self.admin.call('/api/admin/registration/import',p)
        self.assertEqual(code,200,r)
        self.assertEqual(self.admin.call('/api/admin/registration/import',p)[1]['imported'],0)
        accounts=self.admin.call('/api/admin/ops')[1]['accounts']
        a=next(x for x in accounts if x['id']==a['id'])
        self.assertEqual(a['registration_ip'],'192.0.2.45')
        self.assertEqual(a['registered_at'],'2026-12-02T03:25:31+08:00')
        self.assertEqual(a['status'],'registered_pending_subscription')
        self.assertEqual(a['credentials']['customer_ready'],0)
        with app.connect() as c:
            for table in ('account_inventory','account_credentials','registration_jobs','inventory_events','audit'):
                dump=json.dumps([tuple(x) for x in c.execute('SELECT * FROM '+table)])
                self.assertNotIn('TEST_SESSION_NOT_REAL',dump);self.assertNotIn('TEST_MAIL_NOT_REAL',dump)
        self.assertNotIn('TEST_SESSION_NOT_REAL',json.dumps(accounts))
        code,r=self.admin.call('/api/admin/accounts/credentials/view',{'id':a['id'],'password':'Test-admin-93751'})
        self.assertEqual(code,200,r);self.assertEqual(r['session_key'],'TEST_SESSION_NOT_REAL')
        self.assertEqual(self.admin.call('/api/ops/accounts/credentials/status',{'view_token':r['view_token']})[0],200)
        p['results'][0]['credentials']['session_key']='CHANGED_TEST_SESSION'
        self.assertEqual(self.admin.call('/api/admin/registration/import',p)[0],409)

    def test_57_secret_import_requires_admin_reauth_and_confirmation(self):
        a,p=self.registration_payload('details57')
        self.assertEqual(self.customer.call('/api/admin/registration/import',p)[0],403)
        self.assertEqual(self.admin.call('/api/admin/registration/import',dict(p,password='bad-password'))[0],403)
        self.assertEqual(self.admin.call('/api/admin/registration/import',dict(p,credentials_confirmed=False))[0],400)
        self.assertEqual(self.customer.call('/api/admin/accounts/credentials/view',{'id':a['id'],'password':'Test-customer-93751'})[0],403)
        with app.connect() as c:
            self.assertEqual(c.execute('SELECT status FROM account_inventory WHERE id=?',(a['id'],)).fetchone()[0],'platform_pending')
            self.assertFalse(c.execute('SELECT 1 FROM account_credentials WHERE account_id=?',(a['id'],)).fetchone())

    def test_58_registration_details_validation_and_transaction(self):
        a,p=self.registration_payload('details58');job=p['results'][0]
        for field,value in [('registration_ip','http://192.0.2.45'),('registered_at','2026/12/2 03:25:31'),('registered_at','2099-01-01T00:00:00+00:00')]:
            q=dict(p,results=[dict(job,**{field:value})])
            self.assertEqual(self.admin.call('/api/admin/registration/import',q)[0],400)
        for url in ['javascript:alert(1)','http://mail.example.test/','https://user:pass@mail.example.test/']:
            q=dict(p,results=[dict(job,credentials={'pickup_url':url})])
            self.assertEqual(self.admin.call('/api/admin/registration/import',q)[0],400)
        q=dict(p,results=[job,dict(job,job_id='RJ'+'f'*24)])
        self.assertEqual(self.admin.call('/api/admin/registration/import',q)[0],409)
        with app.connect() as c:
            self.assertEqual(c.execute('SELECT status FROM account_inventory WHERE id=?',(a['id'],)).fetchone()[0],'platform_pending')
            self.assertFalse(c.execute('SELECT 1 FROM account_credentials WHERE account_id=?',(a['id'],)).fetchone())

    def test_59_internal_fields_never_delivered_to_customer(self):
        a,o=self.ready_account('details59')
        p={'id':a['id'],'version':0,'platform_password':'TEST-CUSTOMER-PASSWORD','session_key':'TEST_INTERNAL_SESSION','pickup_url':'https://mail.example.test/?key=TEST_INTERNAL_MAIL','confirmed':True,'password':'Test-admin-93751'}
        self.assertEqual(self.admin.call('/api/admin/accounts/credentials',p)[0],200)
        code,r=self.reveal(a);self.assertEqual(code,200,r)
        self.assertEqual(r['platform_password'],'TEST-CUSTOMER-PASSWORD')
        self.assertNotIn('session_key',r);self.assertNotIn('pickup_url',r)
        rows=self.customer.call('/api/ops/accounts')[1]['accounts']
        self.assertTrue(all('registration_ip' not in x and 'registered_at' not in x for x in rows))
        p.update(version=1,platform_password='')
        self.assertEqual(self.admin.call('/api/admin/accounts/credentials',p)[0],200)
        self.assertEqual(self.reveal(a)[0],409)

    def test_60_plaintext_secret_locations_rejected(self):
        a,p=self.registration_payload('details60');job=p['results'][0]
        for extra in [{'session_key':'TEST_SECRET'},{'note':'https://mail.example.test/api/receive?key=TEST_SECRET'},{'credentials':{'unknown':'TEST_SECRET'}}]:
            self.assertEqual(self.admin.call('/api/admin/registration/import',dict(p,results=[dict(job,**extra)]))[0],400)

if __name__=='__main__':unittest.main(verbosity=2)
