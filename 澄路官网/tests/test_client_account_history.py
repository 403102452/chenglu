"""Inactive account visibility and access isolation; disposable DB/loopback only."""
import time,unittest
from unittest.mock import patch
import test_client_native_login as native
import client_login,account_vault

app=native.app

class AccountHistory(unittest.TestCase):
    setUpClass=classmethod(native.DeviceLogin.setUpClass.__func__)
    tearDownClass=classmethod(native.DeviceLogin.tearDownClass.__func__)
    setUp=native.DeviceLogin.setUp
    tearDown=native.DeviceLogin.tearDown
    paid=native.DeviceLogin.paid
    activate=native.DeviceLogin.activate
    call_device=native.DeviceLogin.call_device
    seed=native.DeviceLogin.seed
    start=native.DeviceLogin.start
    poll=native.DeviceLogin.poll

    def listing(self,device):
        code,result=self.call_device(device,'ai-accounts');self.assertEqual(code,200,result)
        return result['data']['accounts']

    def transition(self,ident,state,expiry,event_age=None,created_age=90):
        stamp=int(time.time())
        with app.connect() as c:
            c.execute('UPDATE account_inventory SET status=?,expires_at=?,created_at=? WHERE id=?',(state,expiry,stamp-created_age*86400,ident))
            if event_age is not None:c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(ident,{'revoked':'revoke','disabled':'disable'}.get(state,'assign'),'synthetic history',stamp-event_age*86400))

    def test_long_original_subscription_does_not_extend_revoked_or_disabled_history(self):
        for state in ('revoked','disabled'):
            d,a,_,_=self.seed();self.transition(a,state,int(time.time())+365*86400,event_age=31)
            self.assertEqual(self.listing(d),[])
            self.assertEqual(self.call_device(d,'ai-accounts/login/start',{'accountId':a,'kind':'login'})[0],403)

    def test_recent_terminal_event_is_gray_without_decrypting_old_credentials(self):
        for state in ('revoked','disabled'):
            d,a,_,_=self.seed();self.transition(a,state,int(time.time())+365*86400,event_age=1)
            with patch.object(account_vault,'stored_values',side_effect=AssertionError('inactive credentials must not be decrypted')):
                rows=self.listing(d)
            self.assertEqual(len(rows),1);row=rows[0]
            self.assertEqual(row['id'],a);self.assertEqual(row['state'],state);self.assertFalse(row['hasInvite'])
            self.assertEqual(set(row),{'id','label','email','tier','state','expiresAt','hasInvite','loginMode'})

    def test_expired_history_uses_expiry_and_ignores_unrelated_recent_events(self):
        d,a,_,_=self.seed();stamp=int(time.time());self.transition(a,'assigned',stamp-31*86400)
        with app.connect() as c:c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(a,'health_checked','synthetic',stamp))
        self.assertEqual(self.listing(d),[])
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(stamp-86400,a))
        with patch.object(account_vault,'stored_values',side_effect=AssertionError('expired credentials must not be decrypted')):
            row=self.listing(d)[0]
        self.assertEqual(row['state'],'expired');self.assertFalse(row['hasInvite'])

    def test_missing_transition_evidence_does_not_invent_recent_recovery_date(self):
        d,a,_,_=self.seed();self.transition(a,'revoked',int(time.time())+365*86400)
        self.assertEqual(self.listing(d),[]);self.assertEqual(self.listing(d),[])
        with app.connect() as c:self.assertIsNone(c.execute('SELECT 1 FROM inventory_events WHERE account_id=?',(a,)).fetchone())

    def test_future_event_or_wrong_action_does_not_refresh_history(self):
        d,a,_,_=self.seed();stamp=int(time.time());self.transition(a,'revoked',stamp+86400,event_age=31)
        with app.connect() as c:c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(a,'disable','synthetic',stamp))
        self.assertEqual(self.listing(d),[])
        with app.connect() as c:c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(a,'revoke','synthetic future',stamp+86400))
        self.assertEqual(self.listing(d),[])

    def test_retention_boundary_and_active_long_lived_account(self):
        stamp=1800000000
        row={'status':'revoked','expires_at':stamp+365*86400,'created_at':stamp-90*86400,'state_changed_at':stamp-30*86400}
        self.assertEqual(client_login.display_state(row,stamp),'revoked')
        row['state_changed_at']-=1;self.assertIsNone(client_login.display_state(row,stamp))
        row.update(status='assigned',expires_at=stamp+1);self.assertEqual(client_login.display_state(row,stamp),'assigned')
        row['expires_at']=stamp;self.assertEqual(client_login.display_state(row,stamp),'expired')
        d,a,_,_=self.seed()
        with patch.object(account_vault,'stored_values',return_value=(None,{'pickup_url':'https://claude.ai/join/team#synthetic-private'})):
            row=self.listing(d)[0]
        self.assertTrue(row['hasInvite']);self.assertEqual(row['state'],'assigned');self.assertNotIn('synthetic-private',str(row))

    def test_changed_order_ownership_cannot_expose_account_to_previous_device(self):
        d,a,_,_=self.seed();other,_,other_license,other_order=self.seed();wait=self.start(d,a)
        # Simulate an administrative data migration, not an exposed reassignment
        # action. Only the current authoritative order may see or open this row.
        with app.connect() as c:
            other_user=c.execute("SELECT id FROM users WHERE email='other@example.test'").fetchone()[0]
            c.execute('UPDATE orders SET user_id=? WHERE id=?',(other_user,other_order))
            c.execute('UPDATE client_licenses SET user_id=? WHERE id=?',(other_user,other_license['id']))
            c.execute('UPDATE account_inventory SET order_id=? WHERE id=?',(other_order,a))
        self.assertNotIn(a,{x['id'] for x in self.listing(d)})
        self.assertIn(a,{x['id'] for x in self.listing(other)})
        self.assertEqual(self.poll(d,wait['requestId'])[0],403)
        self.assertEqual(self.call_device(d,'ai-accounts/login/start',{'accountId':a,'kind':'invite'})[0],403)

    def test_revoked_device_and_license_still_fail_before_historical_listing(self):
        d,a,l,_=self.seed();self.transition(a,'revoked',int(time.time())+86400,event_age=1)
        with app.connect() as c:c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(d['deviceId'],))
        self.assertEqual(self.call_device(d,'ai-accounts')[0],403)
        with app.connect() as c:
            c.execute('UPDATE client_devices SET revoked=0 WHERE id=?',(d['deviceId'],))
            c.execute('UPDATE client_licenses SET expires=? WHERE id=?',(int(time.time())-1,l['id']))
        self.assertEqual(self.call_device(d,'ai-accounts')[0],403)

if __name__=='__main__':unittest.main()
