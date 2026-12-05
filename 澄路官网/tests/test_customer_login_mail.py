"""Native handoff and automatic mail boundaries. All identities and mail are synthetic."""
import json,time,unittest
from unittest.mock import patch
from test_workflow import app,Client
import test_workflow as base
import test_account_access as access
import account_login as mail
import email_auth

class CustomerLoginMail(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    ready_account=access.AccountAccess.ready_account
    batch=access.AccountAccess.batch
    inventory_action=access.AccountAccess.inventory_action
    fund=access.AccountAccess.fund
    quoted=access.AccountAccess.quoted
    create=access.AccountAccess.create
    order=access.AccountAccess.order
    action=access.AccountAccess.action
    wallet_balance=access.AccountAccess.wallet_balance
    def setUp(self):
        with app.connect() as c:c.execute('DELETE FROM rate_limits')
        with mail._lock:mail._tickets.clear();mail._access.clear()
        self.secret=app.DATA/'customer-pickup-test';self.secret.write_text('SYNTHETIC-GMAIL-PASSWORD');self.secret.chmod(0o600)
        self.cfg={'mail':{'provider':'cloudflare','domain':'qa.example.com','forward_to':'owner@example.test'},'pickup':{'customer_login_enabled':True,'imap_host':'imap.gmail.com','forwarded':{'domain':'qa.example.com','login_address':'owner@example.test','password_file':str(self.secret),'allowed_senders':{'claude':['login@example.test']}}}}
        self.p=patch('integration_config.load',return_value=self.cfg);self.p.start();self.addCleanup(self.p.stop)
        self.a,self.o=self.ready_account(app.uid('mail'))
        self.payload={'id':self.a['id'],'version':0,'email_login':True,'client_login':True,'confirmed':True,'password':'Test-admin-93751'}
        status,r=self.admin.call('/api/admin/accounts/credentials',self.payload);self.assertEqual(status,200,r)
        self.native=Client(self.base)
    def start(self,client=None,headers=None):return (client or self.customer).call('/api/ops/accounts/launch/start',{'id':self.a['id']},headers)
    def token(self):
        status,r=self.start();self.assertEqual(status,200,r)
        self.assertEqual(set(r),{'ticket','expires_at','account_id'})
        status,claim=self.native.call('/api/client/account-login/claim',{'ticket':r['ticket']});self.assertEqual(status,200,claim)
        self.assertEqual(self.native.call('/api/client/account-login/claim',{'ticket':r['ticket']})[0],403)
        self.assertEqual(claim['email'],self.a['email']);return claim['access_token']
    def native_call(self,action,token,data=None):return self.native.call('/api/client/account-login/'+action,data or {},{'Authorization':'Bearer '+token})
    def read(self,token):return self.native_call('mail',token)
    def fake(self):return {'code':'123456','kind':'email','display_until':int(time.time())+300,'raw':'DO-NOT-EXPOSE','password':'DO-NOT-EXPOSE'}
    def test_owner_session_reauth_and_no_secret_leaks(self):
        self.assertEqual(self.start(self.other)[0],404)
        self.assertEqual(self.start(headers={'X-CSRF-Token':'wrong'})[0],403)
        self.assertEqual(self.start(Client(self.base))[0],401)
        token=self.token()
        self.assertEqual(self.native_call('status','invalid')[0],403)
        self.assertEqual(self.native.call('/api/client/account-login/status',{}, {'Authorization':'Bearer '+token,'Origin':self.base})[0],403)
        with patch.object(mail,'read_email',return_value=self.fake()) as reader:
            status,r=self.read(token);self.assertEqual(status,200,r);self.assertEqual(r['code'],'123456')
            self.assertEqual(reader.call_args.args[0],self.a['email']);self.assertEqual(reader.call_args.kwargs['login_address'],'owner@example.test');self.assertGreaterEqual(reader.call_args.kwargs['since'],int(time.time())-5)
            self.assertNotIn('DO-NOT-EXPOSE',json.dumps(r));self.assertNotIn('SYNTHETIC',json.dumps(r))
            self.assertEqual(self.read(token)[0],429)
        with app.connect() as c:self.assertNotIn('123456',json.dumps([tuple(x) for x in c.execute('SELECT * FROM audit')]))
    def test_old_customer_picker_closed(self):
        for action in ['start','read','status','hide']:
            self.assertEqual(self.customer.call('/api/ops/accounts/login-mail/'+action,{})[0],410)
        self.assertEqual(self.customer.call('/api/ops/accounts/credentials',{'id':self.a['id'],'password':'Test-customer-93751'})[0],409)
    def test_native_card_receipt_is_scoped_and_expires_with_grant(self):
        token=self.token();expiry=int(time.time())+25
        with mail._lock:mail._access[mail.digest(token)]['expires']=expiry
        result={'code':None,'login_url':'https://claude.ai/magic-link#SYNTHETIC','display_until':int(time.time())+600,'received_at':int(time.time()),'email':'other@example.test','raw':'SECRET-BODY'}
        with patch.object(mail,'read_email',return_value=result):
            status,r=self.read(token)
        self.assertEqual(status,200,r);self.assertEqual(r['email'],self.a['email'])
        self.assertEqual(r['display_until'],expiry)
        self.assertEqual(r['login_url'],result['login_url']);self.assertNotIn('SECRET-BODY',json.dumps(r))
        with app.connect() as c:self.assertNotIn('SYNTHETIC',json.dumps([tuple(x) for x in c.execute('SELECT * FROM audit')]))
    def test_authenticated_sender_profile_reaches_native_reader(self):
        self.cfg['pickup']['forwarded']['allowed_senders']={}
        self.cfg['pickup']['forwarded']['sender_profiles']={'claude':'anthropic-login-v1'}
        token=self.token()
        with patch.object(mail,'read_email',return_value=self.fake()) as reader:
            self.assertEqual(self.read(token)[0],200)
            self.assertEqual(reader.call_args.kwargs['sender_profile'],'anthropic-login-v1')
            self.assertEqual(reader.call_args.args[2],[])
        self.cfg['pickup']['forwarded']['sender_profiles']={}
        self.assertEqual(self.native_call('status',token)[0],409)
    def test_refund_during_network_read_blocks_result(self):
        token=self.token()
        def received(*args,**kwargs):
            self.action(self.customer,self.o,'request_refund',reason='测试中途撤销取件权限');return self.fake()
        with patch.object(mail,'read_email',side_effect=received):self.assertEqual(self.read(token)[0],403)
    def test_inventory_and_credentials_changes_revoke_grant(self):
        token=self.token()
        with app.connect() as c:c.execute('UPDATE account_inventory SET version=version+1 WHERE id=?',(self.a['id'],))
        self.assertEqual(self.read(token)[0],403)
        token=self.token();self.assertEqual(self.admin.call('/api/admin/accounts/credentials',dict(self.payload,version=1))[0],200)
        self.assertEqual(self.read(token)[0],403)
    def test_configuration_rotation_and_disable(self):
        token=self.token();self.secret.write_text('ROTATED-SYNTHETIC-PASSWORD');self.assertEqual(self.read(token)[0],403)
        token=self.token()
        def received(*args,**kwargs):self.cfg['pickup']['customer_login_enabled']=False;return self.fake()
        with patch.object(mail,'read_email',side_effect=received):self.assertEqual(self.read(token)[0],409)
        self.assertEqual(self.start()[0],409)
    def test_expiry_new_start_and_logout(self):
        token=self.token();new=self.token();self.assertEqual(self.read(token)[0],403)
        with mail._lock:
            for g in mail._access.values():g['expires']=int(time.time())-1
        self.assertEqual(self.read(new)[0],403)
        token=self.token()
        def received(*args,**kwargs):self.customer.call('/api/logout',{});return self.fake()
        try:
            with patch.object(mail,'read_email',side_effect=received):self.assertEqual(self.read(token)[0],403)
        finally:self.customer.call('/api/login',{'email':'customer@example.test','password':'Test-customer-93751'})
    def test_delivery_and_configuration_gate(self):
        o=self.action(self.admin,self.o,'start_delivery');o=self.action(self.admin,o,'deliver',delivery='已验收客户端一键登录，无需客户取码。');self.assertEqual(o['status'],'delivered')
        self.cfg['pickup']['forwarded']['allowed_senders']={};self.assertEqual(self.start()[0],409)
        self.assertEqual(self.admin.call('/api/admin/accounts/credentials',dict(self.payload,version=1))[0],409)
    def test_ready_requires_identity_and_keeps_revocation_lease(self):
        token=self.token()
        self.assertEqual(self.native_call('report',token,{'state':'ready','verified_email':'other@example.test'})[0],409)
        self.assertEqual(self.native_call('report',token,{'state':'ready','verified_email':self.a['email']})[0],200)
        self.assertEqual(self.read(token)[0],409)
        self.assertEqual(self.native_call('status',token)[0],200)
        self.assertEqual(self.native_call('report',token,{'state':'waiting_mail'})[0],409)
        self.assertEqual(self.native_call('report',token,{'state':'cancelled','reason':'cancelled'})[0],200)
        self.assertEqual(self.native_call('status',token)[0],403)
    def test_delayed_client_claim_keeps_full_login_window_in_admin(self):
        now=int(time.time())
        with patch.object(mail.time,'time',return_value=now):
            code,handoff=self.start();self.assertEqual(code,200,handoff)
        with patch.object(mail.time,'time',return_value=now+55):
            code,claim=self.native.call('/api/client/account-login/claim',{'ticket':handoff['ticket']})
            self.assertEqual(code,200,claim)
        with patch.object(mail.time,'time',return_value=now+301):
            code,listing=self.admin.call('/api/admin/account-login-attempts')
            self.assertEqual(code,200,listing)
            row=next(r for r in listing['attempts'] if r['id']==claim['attempt_id'])
            self.assertEqual(row['state'],'connecting')
            self.assertEqual(self.native_call('report',claim['access_token'],{'state':'ready','verified_email':self.a['email']})[0],200)
    def test_unclaimed_ticket_expires_in_admin_at_handoff_deadline(self):
        now=int(time.time())
        with patch.object(mail.time,'time',return_value=now):
            code,handoff=self.start();self.assertEqual(code,200,handoff)
        with patch.object(mail.time,'time',return_value=now+60):
            code,listing=self.admin.call('/api/admin/account-login-attempts')
            self.assertEqual(code,200,listing)
            row=next(r for r in listing['attempts'] if r['account_id']==self.a['id'])
            self.assertEqual(row['state'],'needs_operator')
            self.assertEqual(self.native.call('/api/client/account-login/claim',{'ticket':handoff['ticket']})[0],403)
    def test_session_only_attestation_and_platform_gate(self):
        save=dict(self.payload,version=1,email_login=False,session_key='SYNTHETIC-OWNED-SESSION')
        self.assertEqual(self.admin.call('/api/admin/accounts/credentials',save)[0],200)
        status,r=self.start();self.assertEqual(status,200,r);self.assertNotIn('SYNTHETIC',json.dumps(r))
        status,r=self.native.call('/api/client/account-login/claim',{'ticket':r['ticket']});self.assertEqual(status,200,r);self.assertEqual(r['session_key'],'SYNTHETIC-OWNED-SESSION')
        self.assertEqual(self.read(r['access_token'])[0],409)
        with app.connect() as c:c.execute("UPDATE account_inventory SET product_id='gpt' WHERE id=?",(self.a['id'],))
        self.assertEqual(self.start()[0],409)
    def test_admin_failure_and_timeout_no_sensitive_data(self):
        token=self.token();self.assertEqual(self.native_call('report',token,{'state':'needs_operator','reason':'verification_required'})[0],200)
        self.assertEqual(self.native_call('status',token)[0],403)
        self.token()
        with app.connect() as c:c.execute('UPDATE account_login_attempts SET expires_at=? WHERE account_id=? AND state=?',(int(time.time())-1,self.a['id'],'connecting'))
        code,r=self.admin.call('/api/admin/account-login-attempts');self.assertEqual(code,200,r);rows=[a for a in r['attempts'] if a['account_id']==self.a['id']];self.assertTrue(all(a['state']=='needs_operator' for a in rows));self.assertNotIn('SYNTHETIC',json.dumps(r));self.assertEqual(self.customer.call('/api/admin/account-login-attempts')[0],403)
    def test_backup_restore_cancels_pending_handoff(self):
        import tempfile,sqlite3
        from pathlib import Path
        from scripts import database_admin
        token=self.token()
        with tempfile.TemporaryDirectory() as folder:
            backup=Path(folder)/'backup.sqlite3';target=Path(folder)/'restore'
            database_admin.backup_database(app.DB,backup)
            database_admin.restore_database(backup,target)
            with sqlite3.connect(target/'chenglu.sqlite3') as c:
                self.assertEqual(c.execute('SELECT state FROM account_login_attempts WHERE account_id=?',(self.a['id'],)).fetchone()[0],'cancelled')
                self.assertEqual(c.execute('SELECT COUNT(*) FROM sessions').fetchone()[0],0)
        self.assertEqual(self.native_call('status',token)[0],200)
    def test_smtp_non_email_username_and_control_characters(self):
        cfg={'auth_mail':{'enabled':True,'host':'smtp.resend.com','port':465,'security':'ssl','username':'resend','from_address':'noreply@example.test','password_file':str(self.secret)}}
        self.assertTrue(email_auth.readiness(cfg)['configured']);cfg['auth_mail']['username']='resend\r\ninjected';self.assertFalse(email_auth.readiness(cfg)['configured'])

class LoginDeadlineMigration(unittest.TestCase):
    def test_existing_attempts_migrate_once_without_resetting_new_deadlines(self):
        import sqlite3
        with sqlite3.connect(':memory:') as c:
            c.execute('CREATE TABLE account_login_attempts(id TEXT PRIMARY KEY,user_id TEXT,account_id TEXT,state TEXT,reason TEXT,created_at INTEGER,updated_at INTEGER)')
            c.execute("INSERT INTO account_login_attempts VALUES('old','u','a','connecting','',1000,1055)")
            mail.initialize(c)
            self.assertEqual(c.execute('SELECT expires_at FROM account_login_attempts').fetchone()[0],1300)
            c.execute('UPDATE account_login_attempts SET expires_at=1355')
            mail.initialize(c)
            self.assertEqual(c.execute('SELECT expires_at FROM account_login_attempts').fetchone()[0],1355)

if __name__=='__main__':unittest.main(verbosity=2)
