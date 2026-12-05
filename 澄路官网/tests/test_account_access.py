import json,tempfile,time,unittest
from pathlib import Path
from unittest.mock import patch
import test_integrations as base
import pickup,mailbox_codes
from test_workflow import app

class AccountAccess(base.Integrations):
    def ready_account(self,key):
        _,rows=self.batch(key);a=self.inventory_action(rows[0],'mailbox_ready',provider_reference='MAIL-'+key)
        a=self.inventory_action(a,'platform_ready',expires_on='2099-01-01')
        self.fund('FUND-'+key);o=self.quoted();o=self.action(self.customer,o,'accept_quote');o=self.action(self.customer,o,'wallet_pay')
        return self.inventory_action(a,'assign',order_id=o['id']),o
    def test_34_official_login_ownership_and_live_revocation(self):
        a,o=self.ready_account('login34')
        code,r=self.customer.call('/api/ops/accounts/login',{'id':a['id']});self.assertEqual(code,200,r);self.assertEqual(r['login_url'],'https://claude.ai/')
        self.assertEqual(self.other.call('/api/ops/accounts/login',{'id':a['id']})[0],404)
        o=self.action(self.customer,o,'request_refund',reason='测试退款期间禁用登录入口')
        self.assertEqual(self.customer.call('/api/ops/accounts/login',{'id':a['id']})[0],403)
    def test_35_expiry_and_unassigned_account_reject_login(self):
        _,rows=self.batch('login35');self.assertEqual(self.customer.call('/api/ops/accounts/login',{'id':rows[0]['id']})[0],404)
        a,o=self.ready_account('expiry35')
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(int(time.time())-1,a['id']))
        self.assertEqual(self.customer.call('/api/ops/accounts/login',{'id':a['id']})[0],403)
    def test_36_admin_registration_mailbox_scope(self):
        _,rows=self.batch('pickup36');a=self.inventory_action(rows[0],'mailbox_ready',provider_reference='MAIL36')
        payload={'id':a['id'],'password':'Test-admin-93751'}
        self.assertEqual(self.customer.call('/api/admin/registration/code',payload)[0],403)
        self.assertEqual(self.admin.call('/api/admin/registration/code',dict(payload,password='wrong-password'))[0],403)
        with tempfile.TemporaryDirectory() as d:
            secret=Path(d)/'mail.txt';secret.write_text('fake-mail-password');secret.chmod(0o600)
            cfg={'pickup':{'imap_host':'imap.migadu.com','accounts':{a['id']:{'email':a['email'],'imap_password_file':str(secret),'allowed_senders':['login@example.test']}}}}
            result={'code':'123456','kind':'email','display_until':int(time.time())+60}
            with patch.object(pickup.config,'load',return_value=cfg),patch.object(pickup,'read_email',return_value=result) as reader:
                status,r=self.admin.call('/api/admin/registration/code',payload);self.assertEqual(status,200,r);self.assertEqual(r['code'],'123456');reader.assert_called_once()
                a=self.inventory_action(a,'platform_ready',expires_on='2099-01-01')
                self.assertEqual(self.admin.call('/api/admin/registration/code',payload)[0],409)
                self.assertEqual(reader.call_count,1)
        with app.connect() as c:
            self.assertEqual(c.execute("SELECT COUNT(*) FROM audit WHERE target=? AND action='registration_code_read'",(a['id'],)).fetchone()[0],1)
    def test_37_mail_parser_sender_recipient_and_purpose(self):
        def mail(body='Verification code: 123456',sender='login@example.test',recipient='owned@example.test'):
            return f'From: {sender}\r\nTo: {recipient}\r\nSubject: Verify email\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n{body}'.encode()
        parse=lambda raw:mailbox_codes.extract_code(raw,'owned@example.test',['login@example.test'])
        self.assertEqual(parse(mail()),'123456')
        for value in [mail(sender='evil@example.test'),mail(recipient='other@example.test'),mail('Reset password: 123456'),mail('Verification codes: 123456 or 987654'),b'x'*65537]:self.assertIsNone(parse(value))
    def test_38_readonly_imap_freshness_and_peek(self):
        now=int(time.time());calls=[]
        body=b'From: login@example.test\r\nTo: owned@example.test\r\nSubject: Verify email\r\n\r\nVerification code: 123456'
        class Fake:
            def __init__(self,*args,**kwargs):calls.append(('connect',args,kwargs))
            def login(self,*args):pass
            def select(self,*args,**kwargs):calls.append(('select',args,kwargs));return 'OK',[]
            def uid(self,command,*args):
                calls.append((command,args))
                if command=='search':return 'OK',[b'1']
                stamp=time.strftime('%d-%b-%Y %H:%M:%S +0000',time.gmtime(now))
                return 'OK',[(f'1 (INTERNALDATE "{stamp}" RFC822.SIZE {len(body)} BODY[] {{{len(body)}}}'.encode(),body)]
            def logout(self):calls.append(('logout',))
        with patch.object(mailbox_codes.imaplib,'IMAP4_SSL',Fake):
            self.assertEqual(mailbox_codes.read_email('owned@example.test','test',['login@example.test'],at=now)['code'],'123456')
            self.assertIsNone(mailbox_codes.read_email('owned@example.test','test',['login@example.test'],at=now+301)['code'])
        self.assertTrue(next(x for x in calls if x[0]=='select')[2]['readonly'])
        self.assertIn('BODY.PEEK',next(x for x in calls if x[0]=='fetch')[1][1])

if __name__=='__main__':unittest.main(verbosity=2)
