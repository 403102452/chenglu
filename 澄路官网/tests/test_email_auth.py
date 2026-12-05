import concurrent.futures
import json
import os
import re
import secrets
import smtplib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch, MagicMock

import email_auth
import test_workflow as base
from scripts import database_admin

app=base.app


class EmailAuth(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)

    def setUp(self):
        secret=app.DATA/'smtp-test-password';secret.write_text('SYNTHETIC-SMTP-PASSWORD');secret.chmod(0o600)
        self.config={'auth_mail':{'enabled':True,'host':'smtp.example.test','port':465,'security':'ssl',
                     'username':'sender@example.test','from_address':'sender@example.test',
                     'password_file':str(secret),'daily_limit':1000}}
        self.config_patch=patch('integration_config.load',return_value=self.config);self.config_patch.start()
        self.addCleanup(self.config_patch.stop)
        self.mail=[]
        self.mail_patch=patch('email_auth.send_code',side_effect=lambda cfg,email,code,purpose:self.mail.append((email,code,purpose)))
        self.sender=self.mail_patch.start();self.addCleanup(self.mail_patch.stop)
        with app.connect() as c:c.execute("DELETE FROM rate_limits WHERE key LIKE 'mail-%'")
        self.client=base.Client(self.base)

    def request(self,email=None,purpose='register',request_key=None):
        email=email or secrets.token_hex(8)+'@example.test'
        body={'email':email,'purpose':purpose,'request_key':request_key or secrets.token_hex(16)}
        status,result=self.client.call('/api/auth/code',body)
        self.assertEqual(status,200,result)
        return dict(body,challenge_id=result['challenge_id'],email_code=self.mail[-1][1]),result

    def complete(self,request,client=None,**changes):
        data=dict(request,password='Test-new-password-98765');data.update(changes)
        return (client or self.client).call('/api/auth/reset' if request['purpose']=='reset' else '/api/register',data)

    def allow_resend(self):
        with app.connect() as c:c.execute("DELETE FROM rate_limits WHERE key LIKE 'mail-code:minute:%'")

    def test_01_verified_registration_and_secret_isolation(self):
        request,result=self.request()
        self.assertEqual(set(result),{'challenge_id','expires_in','retry_after','message'})
        self.assertNotIn(request['email_code'],json.dumps(result))
        code,data=self.complete(request);self.assertEqual(code,200,data)
        self.assertEqual(data['user']['email'],request['email']);self.assertEqual(data['user']['role'],'customer')
        with app.connect() as c:
            row=dict(c.execute('SELECT * FROM email_auth_challenges WHERE id=?',(request['challenge_id'],)).fetchone())
            self.assertEqual(row['state'],'consumed');self.assertNotEqual(row['code_hash'],request['email_code'])
            self.assertEqual(c.execute('SELECT email FROM verified_customer_emails WHERE user_id=?',(data['user']['id'],)).fetchone()[0],request['email'])
            self.assertEqual(c.execute('SELECT target FROM audit WHERE action=? AND actor_id=?',('email_verified_register',data['user']['id'])).fetchone()[0],data['user']['id'])
        self.assertEqual(self.complete(request)[0],400)
        self.assertEqual(self.client.call('/api/register',{'email':'no-code@example.test','password':'Test-password-98765'})[0],400)

    def test_02_wrong_attempts_commit_and_lock(self):
        request,_=self.request();wrong='000000' if request['email_code']!='000000' else '000001'
        for _ in range(5):self.assertEqual(self.complete(dict(request,email_code=wrong))[0],400)
        with app.connect() as c:
            row=c.execute('SELECT attempts,state FROM email_auth_challenges WHERE id=?',(request['challenge_id'],)).fetchone()
            self.assertEqual(tuple(row),(5,'failed'))
        self.assertEqual(self.complete(request)[0],400)

    def test_03_reset_keeps_customer_assets_and_revokes_every_session(self):
        request,_=self.request();_,registered=self.complete(request);user_id=registered['user']['id'];email=request['email']
        second=base.Client(self.base)
        self.assertEqual(second.call('/api/login',{'email':email,'password':'Test-new-password-98765'})[0],200)
        code,order=self.client.call('/api/orders',{'products':['claude'],'notes':'Recovery test','request_key':'recovery-order'})
        self.assertEqual(code,200,order)
        with app.connect() as c:
            c.execute("INSERT INTO wallet_ledger(user_id,delta,kind,reference,created_at) VALUES(?,1234,'topup','RECOVERY-TEST',?)",(user_id,app.now()))
        self.allow_resend();reset,_=self.request(email,'reset')
        code,result=self.complete(reset,password='Changed-password-12345')
        self.assertEqual(code,200,result)
        self.assertEqual(self.client.call('/api/orders')[0],401);self.assertEqual(second.call('/api/orders')[0],401)
        self.assertEqual(second.call('/api/login',{'email':email,'password':'Test-new-password-98765'})[0],401)
        code,logged=second.call('/api/login',{'email':email,'password':'Changed-password-12345'})
        self.assertEqual(code,200,logged);self.assertEqual(logged['user']['id'],user_id)
        self.assertEqual(second.call('/api/ops/wallet')[1]['balance_cents'],1234)
        self.assertEqual(second.call('/api/orders')[1]['orders'][0]['id'],order['id'])

    def test_04_unknown_and_admin_reset_do_not_disclose_or_reset(self):
        unknown,result=self.request(purpose='reset')
        self.assertEqual(self.complete(unknown)[0],400)
        admin,other=self.request('admin@example.test','reset')
        self.assertEqual(result['message'],other['message']);self.assertEqual(set(result),set(other))
        self.assertEqual(self.complete(admin)[0],400)
        with app.connect() as c:
            self.assertTrue(app.check_password('Test-admin-93751',c.execute("SELECT password FROM users WHERE email='admin@example.test'").fetchone()[0]))

    def test_05_expiry_purpose_email_and_new_code_invalidation(self):
        request,_=self.request()
        self.assertEqual(self.complete(dict(request,email='wrong@example.test'))[0],400)
        self.assertEqual(self.complete(dict(request,purpose='reset'))[0],400)
        self.allow_resend();new,_=self.request(request['email'])
        self.assertEqual(self.complete(request)[0],400)
        with app.connect() as c:c.execute('UPDATE email_auth_challenges SET expires_at=? WHERE id=?',(app.now()-1,new['challenge_id']))
        self.assertEqual(self.complete(new)[0],400)

    def test_06_changed_password_invalidates_earlier_reset(self):
        request,_=self.request();self.assertEqual(self.complete(request)[0],200)
        self.allow_resend();reset,_=self.request(request['email'],'reset')
        self.assertEqual(self.client.call('/api/password',{'old_password':'Test-new-password-98765','new_password':'Changed-later-password-123'})[0],200)
        self.assertEqual(self.complete(reset)[0],400)

    def test_07_idempotency_cooldown_and_smtp_failure(self):
        request,_=self.request();count=len(self.mail)
        data={k:request[k] for k in ('email','purpose','request_key')}
        code,retry=self.client.call('/api/auth/code',data);self.assertEqual(code,200,retry)
        self.assertEqual(retry['challenge_id'],request['challenge_id']);self.assertEqual(len(self.mail),count)
        self.assertEqual(self.client.call('/api/auth/code',dict(data,email='different@example.test'))[0],409)
        self.assertEqual(self.client.call('/api/auth/code',dict(data,request_key='new-request'))[0],429)
        failed=dict(data,email='failure@example.test',request_key='failed-request')
        self.sender.side_effect=smtplib.SMTPException('SECRET FROM SMTP SERVER')
        code,result=self.client.call('/api/auth/code',failed)
        self.assertEqual(code,503,result);self.assertNotIn('SECRET',json.dumps(result))
        with app.connect() as c:self.assertEqual(c.execute('SELECT state FROM email_auth_challenges WHERE request_key=?',('failed-request',)).fetchone()[0],'failed')

    def test_08_concurrent_registration_consumes_code_once(self):
        request,_=self.request();clients=[base.Client(self.base),base.Client(self.base)]
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            results=list(pool.map(lambda client:self.complete(request,client),clients))
        self.assertEqual(sorted(r[0] for r in results),[200,400])
        with app.connect() as c:self.assertEqual(c.execute('SELECT COUNT(*) FROM users WHERE email=?',(request['email'],)).fetchone()[0],1)

    def test_09_config_off_and_production_fail_closed(self):
        self.config['auth_mail']['enabled']=False
        self.assertFalse(self.client.call('/api/auth/options')[1]['reset_available'])
        with patch.dict(os.environ,{'CHENGLU_PRODUCTION':'1'}):
            options=self.client.call('/api/auth/options')[1]
            self.assertTrue(options['registration_requires_code']);self.assertFalse(options['registration_available'])
            self.assertEqual(self.client.call('/api/register',{'email':'prod@example.test','password':'Test-password-123'})[0],503)
        self.config['auth_mail']['enabled']=True;self.config['auth_mail']['security']='plain'
        options=self.client.call('/api/auth/options')[1];self.assertFalse(options['registration_available'])
        Path(self.config['auth_mail']['password_file']).chmod(0o644)
        self.assertFalse(email_auth.readiness(self.config)['configured'])

    def test_explicit_password_mode_registers_without_mail_in_production(self):
        self.config['auth_mail'].update(enabled=False,registration_mode='password')
        email=secrets.token_hex(8)+'@example.test'
        with patch.dict(os.environ,{'CHENGLU_PRODUCTION':'1'}):
            options=self.client.call('/api/auth/options')[1]
            self.assertTrue(options['registration_available']);self.assertFalse(options['registration_requires_code'])
            self.assertFalse(options['reset_available']);self.assertTrue(options['password_registration'])
            self.assertEqual(self.client.call('/api/register',{'email':email,'password':'short'})[0],400)
            code,data=self.client.call('/api/register',{'email':email,'password':'Test-password-only-123'})
            self.assertEqual(code,200,data);self.assertEqual(data['user']['role'],'customer')
            self.assertEqual(self.client.call('/api/register',{'email':email,'password':'Test-password-only-123'})[0],409)
            self.assertEqual(base.Client(self.base).call('/api/login',{'email':email,'password':'Test-password-only-123'})[0],200)
            self.assertEqual(self.client.call('/api/auth/code',{'email':email,'purpose':'reset','request_key':secrets.token_hex(16)})[0],503)
        self.sender.assert_not_called()
        with app.connect() as c:self.assertIsNone(c.execute('SELECT * FROM verified_customer_emails WHERE user_id=?',(data['user']['id'],)).fetchone())

    def test_unknown_registration_mode_does_not_enable_password_fallback(self):
        for section in [{'enabled':False,'registration_mode':'passwrod'},[],{'enabled':False,'registration_mode':'email_code'}]:
            self.config['auth_mail']=section
            with patch.dict(os.environ,{'CHENGLU_PRODUCTION':'1'}):
                options=self.client.call('/api/auth/options')[1]
                self.assertTrue(options['registration_requires_code']);self.assertFalse(options['registration_available'])

    def test_10_tls_transport_and_no_downgrade(self):
        self.mail_patch.stop()
        smtp=MagicMock();smtp.send_message.return_value={}
        with patch('email_auth.smtplib.SMTP_SSL',return_value=smtp) as connect:
            email_auth.send_code(self.config['auth_mail'],'recipient@example.test','123456','register')
            context=connect.call_args.kwargs['context'];self.assertTrue(context.check_hostname)
            self.assertEqual(context.verify_mode,2)
            message=smtp.send_message.call_args.args[0];self.assertIn('123456',message.get_content())
            self.assertEqual(str(message['To']),'recipient@example.test')
            smtp.close.assert_called_once()
        config=dict(self.config['auth_mail'],security='starttls',port=587);smtp=MagicMock();smtp.starttls.side_effect=smtplib.SMTPNotSupportedError('No TLS')
        with patch('email_auth.smtplib.SMTP',return_value=smtp):
            with self.assertRaises(smtplib.SMTPNotSupportedError):email_auth.send_code(config,'recipient@example.test','123456','reset')
            smtp.login.assert_not_called();smtp.send_message.assert_not_called();smtp.close.assert_called_once()

    def test_11_backup_restore_invalidates_active_codes(self):
        request,_=self.request()
        with tempfile.TemporaryDirectory() as temp:
            target=Path(temp)/'backup.sqlite3';database_admin.backup_database(app.DB,target)
            restored=Path(temp)/'restored';database_admin.restore_database(target,restored)
            with database_admin.readonly(restored/'chenglu.sqlite3') as c:
                self.assertEqual(c.execute('SELECT state FROM email_auth_challenges WHERE id=?',(request['challenge_id'],)).fetchone()[0],'invalidated')

    def test_12_smtp_io_does_not_hold_database_write_lock(self):
        def sender(*args):
            with app.connect() as c:
                c.execute('BEGIN IMMEDIATE');c.execute("UPDATE settings SET value=value WHERE key='contactLabel'")
            self.mail.append((args[1],args[2],args[3]))
        self.sender.side_effect=sender
        self.request()


if __name__=='__main__':unittest.main(verbosity=2)
