import copy,json,tempfile,time,unittest,sys
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from cloudflare_mail import Cloudflare,RoutingError
import mailbox_codes,mailbox_jobs,pickup
from scripts import register_accounts as runner
import test_account_access as base
from test_workflow import app

class Routing(unittest.TestCase):
    def provider(self):
        p=Cloudflare({'zone_id':'a'*32,'forward_to':'owner@gmail.com'},'TEST_ONLY')
        rule={'enabled':True,'actions':[{'type':'forward','value':['owner@gmail.com']}],'matchers':[{'type':'all'}]}
        responses={p.base:{'name':'example.com','status':'active','account':{'id':'b'*32}},p.base+'/email/routing':{'enabled':True},p.base+'/email/routing/rules/catch_all':rule,'accounts/'+'b'*32+'/email/routing/addresses?per_page=50&page=1':[{'email':'owner@gmail.com','verified':'2026-01-01'}],p.base+'/email/routing/rules?per_page=50&page=1':[]}
        p.request=lambda path:{'result':copy.deepcopy(responses[path])};return p,responses
    def test_active_catchall_and_conflicting_named_rules(self):
        p,r=self.provider();self.assertTrue(p.domain('example.com')['can_receive'])
        self.assertEqual(p.ensure_address('example.com','alice','local')['address'],'alice@example.com')
        p.rules=[{'enabled':True,'matchers':[{'type':'literal','field':'to','value':'alice@example.com'}],'actions':[{'type':'drop'}]}]
        with self.assertRaises(RoutingError):p.ensure_address('example.com','alice','local')
        self.assertEqual(p.ensure_address('example.com','bob','local')['address'],'bob@example.com')
    def test_inactive_wrong_domain_unverified_or_wrong_target_rejected(self):
        for change in ('inactive','wrong_domain','unverified','wrong_target','disabled'):
            p,r=self.provider()
            if change=='inactive':r[p.base]['status']='pending'
            if change=='wrong_domain':r[p.base]['name']='other.example.com'
            if change=='unverified':r['accounts/'+'b'*32+'/email/routing/addresses?per_page=50&page=1'][0]['verified']=None
            if change=='wrong_target':r[p.base+'/email/routing/rules/catch_all']['actions'][0]['value']=['other@gmail.com']
            if change=='disabled':r[p.base+'/email/routing']['enabled']=False
            with self.subTest(change=change),self.assertRaises(RoutingError):p.domain('example.com')
    def test_pagination_does_not_miss_overrides(self):
        p,r=self.provider();p.request=lambda path:{'result':[{'id':path}]*50,'result_info':{'total_pages':2}}
        self.assertEqual(len(p.pages('rules')),100)
    def test_forwarded_recipient_and_authenticated_sender(self):
        raw=b'Authentication-Results: mx.google.com; dkim=pass header.i=@mail.example.test\r\nFrom: login@mail.example.test\r\nTo: alice@example.com\r\nDelivered-To: owner@gmail.com\r\nSubject: Verification code\r\n\r\nYour verification code: 123456'
        parse=lambda raw,to='alice@example.com':mailbox_codes.extract_code(raw,to,['login@mail.example.test'],True)
        self.assertEqual(parse(raw),'123456');self.assertIsNone(parse(raw,'bob@example.com'))
        for bad in (raw.replace(b'dkim=pass',b'dkim=fail'),raw.replace(b'header.i=@mail.example.test',b'header.i=@evil.example.test'),raw.replace(b'mx.google.com;',b'attacker.test;'),raw.replace(b'Your verification',b'Reset password verification')):self.assertIsNone(parse(bad))
    def test_gmail_login_and_recipient_query_are_separate(self):
        calls=[];now=int(time.time())
        raw=b'Authentication-Results: mx.google.com; dkim=pass header.i=@mail.example.test\r\nFrom: login@mail.example.test\r\nTo: alice@example.com\r\nSubject: Verify email\r\n\r\nVerification code: 123456'
        class IMAP:
            def __init__(self,*a,**kw):pass
            def list(self):return 'OK',[]
            def login(self,*a):calls.append(('login',a))
            def select(self,*a,**kw):assert kw['readonly'];return 'OK',[]
            def uid(self,cmd,*a):
                calls.append((cmd,a))
                if cmd=='search':return 'OK',[b'1']
                stamp=time.strftime('%d-%b-%Y %H:%M:%S +0000',time.gmtime(now))
                return 'OK',[(f'1 (INTERNALDATE "{stamp}" RFC822.SIZE {len(raw)})'.encode(),raw)]
            def logout(self):pass
        with patch.object(mailbox_codes.imaplib,'IMAP4_SSL',IMAP):
            kwargs=dict(host='imap.gmail.com',at=now,login_address='owner@gmail.com')
            self.assertEqual(mailbox_codes.read_email('alice@example.com','FAKE',['login@mail.example.test'],**kwargs)['code'],'123456')
            self.assertIsNone(mailbox_codes.read_email('alice@example.com','FAKE',['login@mail.example.test'],since=now+1,**kwargs)['code'])
        self.assertEqual(calls[0],('login',('owner@gmail.com','FAKE')))
        self.assertIn('"alice@example.com"',next(x[1] for x in calls if x[0]=='search'))
    def test_session_capture_only_current_task_official_secure_cookie(self):
        class Context:
            def cookies(self,url):
                assert url=='https://claude.ai/'
                return [{'name':'sessionKey','domain':'.claude.ai','secure':True,'value':'TEST_ONLY'}]
        self.assertEqual(runner.own_claude_session(Context(),{'product_id':'claude'}),'TEST_ONLY')
        self.assertEqual(runner.own_claude_session(Context(),{'product_id':'gpt'}),'')
    def test_result_file_private(self):
        with tempfile.TemporaryDirectory() as d:
            path=Path(d)/'results.json';runner.save_report(path,[{'job_id':'test','credentials':{'session_key':'TEST_ONLY'}}]);self.assertEqual(path.stat().st_mode&0o777,0o600)
    def test_claude_link_scope_and_ambiguity(self):
        raw=b'Authentication-Results: mx.google.com; dkim=pass header.i=@mail.example.test\r\nFrom: login@mail.example.test\r\nTo: alice@example.com\r\nSubject: Sign in to Claude\r\nContent-Type: text/html\r\n\r\n<a href="https://claude.ai/magic-link?token=TEST_ONLY">Sign in to Claude</a>'
        parse=lambda body:mailbox_codes.extract_code(body,'alice@example.com',['login@mail.example.test'],True,True)
        self.assertEqual(parse(raw),{'login_url':'https://claude.ai/magic-link?token=TEST_ONLY'})
        for bad in (raw.replace(b'claude.ai/',b'claude.ai.evil.test/'),raw.replace(b'https:',b'http:'),raw.replace(b'magic-link?',b'other-path?'),raw+b'<a href="https://claude.ai/magic-link?token=OTHER">Sign in</a>'):
            self.assertIsNone(parse(bad))
        self.assertIsNone(mailbox_codes.extract_code(raw,'alice@example.com',['login@mail.example.test'],True,False))
    def test_result_upload_rejects_remote_http_and_redirect_targets(self):
        for url in ['http://example.com','https://user:pass@example.com','https://example.com/path','https://example.com#bad']:
            with self.assertRaises(ValueError):runner.submit_results([],{'portal':{'base_url':url}})

class ForwardedFlow(base.AccountAccess):
    def test_cloudflare_queue_and_forwarded_pickup(self):
        with tempfile.TemporaryDirectory() as d:
            token=Path(d)/'token';token.write_text('TEST_ONLY');token.chmod(0o600)
            cfg={'mail':{'provider':'cloudflare','domain':'qa.example.com','zone_id':'a'*32,'api_key_file':str(token),'forward_to':'owner@gmail.com'},'pickup':{'imap_host':'imap.gmail.com','forwarded':{'domain':'qa.example.com','login_address':'owner@gmail.com','password_file':str(token),'allowed_senders':{'claude':['login@mail.example.test']}}}}
            with patch.object(mailbox_jobs.integration_config,'load',return_value=cfg):
                batch,rows=self.batch('forwarded-new')
                code,p=self.admin.call('/api/admin/mailbox-jobs/preview',{'batch_id':batch});self.assertEqual(code,200,p);self.assertEqual(p['provider'],'cloudflare')
                data={'batch_id':batch,'request_key':'forwarded-new-request','scope':p['scope'],'confirm_routing':True}
                self.assertEqual(self.admin.call('/api/admin/mailbox-jobs/start',data)[0],200)
                class Provider:
                    kind='cloudflare'
                    def __init__(self,*a):pass
                    def domain(self,d):return {'activated_at':True,'can_receive':True}
                    def ensure_address(self,d,l,n):return {'address':l+'@'+d,'name':n}
                mailbox_jobs.Worker(app.connect,d,Provider,0).run_one()
                self.assertEqual(self.admin.call('/api/admin/mailbox-jobs')[1]['mailbox_jobs'][0]['state'],'completed')
                a=next(x for x in self.admin.call('/api/admin/ops')[1]['accounts'] if x['id']==rows[0]['id'])
                self.assertEqual(a['status'],'platform_pending');self.assertIn('Cloudflare',a['evidence'])
                result={'code':'123456','kind':'email','display_until':int(time.time())+60}
                with patch.object(pickup,'read_email',return_value=result) as read:
                    status,r=self.admin.call('/api/admin/registration/code',{'id':a['id'],'password':'Test-admin-93751'});self.assertEqual(status,200,r)
                    self.assertEqual(read.call_args.args[0],a['email']);self.assertEqual(read.call_args.kwargs['login_address'],'owner@gmail.com')
                task=self.admin.call('/api/admin/registration/export',{'batch_id':batch})[1]['jobs'][0]
                report={'format':1,'results':[dict(task,outcome='needs_action',note='需要官方验证')]}
                self.assertEqual(self.admin.call('/api/admin/registration/import',report)[0],200)
                record=next(x for x in self.admin.call('/api/admin/ops')[1]['accounts'] if x['email']==task['email'])
                self.assertEqual(record['registration']['outcome'],'needs_action')
                self.assertEqual(self.customer.call('/api/admin/mailbox-jobs')[0],403)

if __name__=='__main__':unittest.main()
