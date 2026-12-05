"""Device -> one-use ticket -> automatic login -> lease revocation, isolated HTTP."""
import copy,time,unittest
from unittest.mock import patch
import test_client_native_login as native
import test_workflow as base
from test_native_gmail_login import CFG,Gmail,message
import account_login,mailbox_codes

app=base.app
class DeviceAutomaticLogin(unittest.TestCase):
    setUpClass=classmethod(native.DeviceLogin.setUpClass.__func__)
    tearDownClass=classmethod(native.DeviceLogin.tearDownClass.__func__)
    tearDown=native.DeviceLogin.tearDown
    paid=native.DeviceLogin.paid
    activate=native.DeviceLogin.activate
    call_device=native.DeviceLogin.call_device
    seed=native.DeviceLogin.seed
    def setUp(self):
        native.DeviceLogin.setUp(self)
        with account_login._lock:account_login._tickets.clear();account_login._access.clear()
        with app.connect() as c:c.execute('DELETE FROM account_login_attempts')
        self.cfg=copy.deepcopy(CFG)
        self.secret=app.DATA/'device-auto-mail-secret';self.secret.write_text('SYNTHETIC');self.secret.chmod(0o600)
        self.cfg['pickup']['forwarded']['password_file']=str(self.secret)
        p=patch('integration_config.load',return_value=self.cfg);p.start();self.addCleanup(p.stop)
        self.d,self.a,self.license,self.order=self.seed()
        status,result=self.admin.call('/api/admin/accounts/credentials',{'id':self.a,'version':0,'email_login':True,'client_login':True,'confirmed':True,'password':'Test-admin-93751'})
        self.assertEqual(status,200,result)
        self.raw=base.Client(self.base)
    def start(self,device=None,account=None):
        return self.call_device(device or self.d,'ai-accounts/launch',{'accountId':account or self.a})
    def claim(self):
        status,result=self.start();self.assertEqual(status,200,result);ticket=result['data']['ticket']
        status,value=self.raw.call('/api/client/account-login/claim',{'ticket':ticket})
        self.assertEqual(status,200,value);self.assertEqual(value['session_key'],'')
        self.assertEqual(self.raw.call('/api/client/account-login/claim',{'ticket':ticket})[0],403)
        return value['access_token']
    def call(self,token,action='status',data=None):
        return self.raw.call('/api/client/account-login/'+action,data or {},{'Authorization':'Bearer '+token})
    def test_device_email_login_report_and_session_independence(self):
        token=self.claim();address=self.a+'@example.test'
        fake=Gmail([(int(time.time()),message(address))],address)
        with patch.object(mailbox_codes,'verified_imap',return_value=fake):
            status,result=self.call(token,'mail');self.assertEqual(status,200,result)
            self.assertEqual(result['email'],address);self.assertEqual(result['login_url'],'https://claude.ai/magic-link#synthetic')
        self.assertEqual(self.call(token,'report',{'state':'ready','verified_email':'other@example.test'})[0],409)
        self.assertEqual(self.call(token,'report',{'state':'ready','verified_email':address})[0],200)
        self.assertEqual(self.call(token,'mail')[0],409)
        self.customer.call('/api/logout',{})
        try:self.assertEqual(self.call(token)[0],200)
        finally:self.customer.call('/api/login',{'email':'customer@example.test','password':'Test-customer-93751'})
        with app.connect() as c:self.assertEqual(c.execute('SELECT state FROM account_login_attempts ORDER BY created_at DESC LIMIT 1').fetchone()[0],'ready')
    def test_other_device_rejected_and_new_attempt_cancels_old(self):
        other,_,_,_=self.seed();self.assertEqual(self.start(device=other)[0],403)
        old=self.claim();self.claim();self.assertEqual(self.call(old)[0],403)
    def test_device_revocation_refund_and_rotation_rechecked(self):
        for mode in ('revoke','refund','rotate'):
            with self.subTest(mode=mode):
                token=self.claim()
                with app.connect() as c:
                    if mode=='revoke':c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(self.d['deviceId'],))
                    elif mode=='refund':c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(self.order,))
                    else:c.execute("UPDATE client_devices SET token_hash='rotated' WHERE id=?",(self.d['deviceId'],))
                self.assertEqual(self.call(token)[0],403)
                with app.connect() as c:
                    c.execute('UPDATE client_devices SET revoked=0,token_hash=? WHERE id=?',(account_login.digest(self.d['deviceToken']),self.d['deviceId']))
                    c.execute("UPDATE orders SET status='delivering' WHERE id=?",(self.order,))
    def test_configuration_changes_during_mail_read_discard_result(self):
        token=self.claim()
        def changed(*args,**kwargs):
            with app.connect() as c:c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(self.d['deviceId'],))
            return {'login_url':'https://claude.ai/magic-link#discard','display_until':int(time.time())+60}
        with patch.object(account_login,'read_email',side_effect=changed):
            status,value=self.call(token,'mail');self.assertEqual(status,403);self.assertNotIn('login_url',value)
    def test_expired_ticket_and_banned_customer(self):
        status,result=self.start();self.assertEqual(status,200,result)
        with account_login._lock:account_login._tickets[account_login.digest(result['data']['ticket'])]['expires']=int(time.time())-1
        self.assertEqual(self.raw.call('/api/client/account-login/claim',{'ticket':result['data']['ticket']})[0],403)
        with app.connect() as c:
            user=c.execute('SELECT user_id FROM orders WHERE id=?',(self.order,)).fetchone()[0]
            c.execute('INSERT OR REPLACE INTO client_customer_status VALUES(?,1)',(user,))
        try:self.assertEqual(self.start()[0],403)
        finally:
            with app.connect() as c:c.execute('DELETE FROM client_customer_status WHERE user_id=?',(user,))

if __name__=='__main__':unittest.main()
