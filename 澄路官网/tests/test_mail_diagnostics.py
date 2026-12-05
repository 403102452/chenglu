import copy,json,tempfile,time,unittest
from pathlib import Path
from unittest.mock import patch
import integration_config,mail_diagnostics
from cloudflare_mail import Cloudflare,RoutingError
from operations import OpsError
import test_workflow as base

class Diagnostics(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name)
        for name in ('token','password'):
            p=self.root/name;p.write_text('SYNTHETIC_SECRET_'+name);p.chmod(0o600)
        self.cfg={'mail':{'provider':'cloudflare','domain':'example.com','zone_id':'a'*32,'api_key_file':str(self.root/'token'),'forward_to':'owner@gmail.com'},'pickup':{'imap_host':'imap.gmail.com','forwarded':{'domain':'example.com','login_address':'owner@gmail.com','password_file':str(self.root/'password'),'allowed_senders':{'claude':['login@mail.example.test']}}}}
        mail_diagnostics._last=None;self.config=patch.object(integration_config,'load',return_value=self.cfg);self.config.start()
    def tearDown(self):self.config.stop();self.temp.cleanup();mail_diagnostics._last=None
    def provider(self,status='active'):
        class Provider:
            def __init__(self,*args):self.base='test'
            def request(self,path):return {'result':{'name':'example.com','status':status}}
            def domain(self,domain):return {'can_receive':True}
        return Provider
    def imap(self):
        class IMAP:
            def __init__(self,host,port,**kwargs):assert host=='imap.gmail.com' and port==993 and kwargs['ssl_context'].check_hostname
            def login(self,address,password):assert address=='owner@gmail.com'
            def select(self,folder,readonly):assert readonly is True;return 'OK',[]
            def uid(self,*args):raise AssertionError('Diagnostics must not read any messages')
            def logout(self):pass
        return IMAP
    def test_connection_pass_does_not_claim_real_mail_or_expose_secrets(self):
        with patch.object(mail_diagnostics,'Cloudflare',self.provider()),patch.object(mail_diagnostics.imaplib,'IMAP4_SSL',self.imap()):r=mail_diagnostics.check()
        self.assertTrue(r['connection_ready']);self.assertFalse(r['real_message_verified']);self.assertFalse(mail_diagnostics.latest()['stale'])
        self.assertNotIn('SYNTHETIC_SECRET',json.dumps(r));self.assertNotIn(str(self.root),json.dumps(r))
        r['checks'].clear();self.assertTrue(mail_diagnostics.latest()['checks'])
    def test_pending_domain_and_absent_password_stay_incomplete(self):
        (self.root/'password').unlink()
        with patch.object(mail_diagnostics,'Cloudflare',self.provider('pending')),patch.object(mail_diagnostics.imaplib,'IMAP4_SSL',side_effect=AssertionError('No password, no login')):r=mail_diagnostics.check()
        self.assertFalse(r['connection_ready']);self.assertEqual(r['domain_status'],'pending');self.assertFalse(r['routing_ready']);self.assertFalse(r['gmail_login'])
    def test_empty_sender_lists_are_not_ready(self):
        self.cfg['pickup']['forwarded']['allowed_senders']={'claude':[]}
        self.assertFalse(integration_config.readiness()['pickup']['configured'])
        with patch.object(mail_diagnostics,'Cloudflare',self.provider()),patch.object(mail_diagnostics.imaplib,'IMAP4_SSL',self.imap()):self.assertFalse(mail_diagnostics.check()['connection_ready'])
    def test_rotated_credential_stale_and_changed_config_invalidate_cache(self):
        with patch.object(mail_diagnostics,'Cloudflare',self.provider()),patch.object(mail_diagnostics.imaplib,'IMAP4_SSL',self.imap()):r=mail_diagnostics.check()
        with patch.object(mail_diagnostics.time,'time',return_value=r['checked_at']+301):self.assertTrue(mail_diagnostics.latest()['stale'])
        (self.root/'token').write_text('NEW_SYNTHETIC_SECRET');self.assertIsNone(mail_diagnostics.latest())
    def test_concurrent_check_and_changed_config_are_rejected(self):
        mail_diagnostics._lock.acquire()
        try:
            with self.assertRaises(OpsError):mail_diagnostics.check()
        finally:mail_diagnostics._lock.release()
        baseprovider=self.provider()
        class Changed(baseprovider):
            def domain(inner,d):self.cfg['mail']['forward_to']='changed@gmail.com';return {}
        with patch.object(mail_diagnostics,'Cloudflare',Changed),self.assertRaises(OpsError):mail_diagnostics.check()
        self.assertIsNone(mail_diagnostics.latest())
    def test_provider_total_time_budget(self):
        p=Cloudflare(self.cfg['mail'],'FAKE');p.deadline=time.monotonic()-1
        with patch.object(p.opener,'open',side_effect=AssertionError('Expired budget must not request')),self.assertRaises(RoutingError):p.request('zones/test')

class DiagnosticsHTTP(unittest.TestCase):
    @classmethod
    def setUpClass(cls):base.Workflow.setUpClass.__func__(cls)
    @classmethod
    def tearDownClass(cls):base.Workflow.tearDownClass.__func__(cls)
    def test_admin_only_csrf_rate_limit_and_redacted_audit(self):
        report={'checked_at':int(time.time()),'checks':[],'connection_ready':False}
        with patch.object(mail_diagnostics,'check',return_value=report) as check:
            self.assertEqual(self.customer.call('/api/admin/mail/check',{})[0],403)
            self.assertEqual(self.admin.call('/api/admin/mail/check',{},headers={'X-CSRF-Token':'wrong'})[0],403)
            for _ in range(2):self.assertEqual(self.admin.call('/api/admin/mail/check',{})[0],200)
            self.assertEqual(self.admin.call('/api/admin/mail/check',{})[0],429);self.assertEqual(check.call_count,2)
        with base.app.connect() as c:self.assertEqual(c.execute("SELECT COUNT(*) FROM audit WHERE action='mail_connection_checked'").fetchone()[0],2)

if __name__=='__main__':unittest.main()
