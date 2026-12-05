"""Device-scoped display feed; no host network changes and no external service."""
import base64,json,os,subprocess,tempfile,time,unittest,uuid
from pathlib import Path
from unittest.mock import patch
from cryptography.hazmat.primitives.serialization import load_pem_public_key
import test_ingress_authority as fixture
import test_workflow as base
app=fixture.app

class DeviceNetworkStatus(unittest.TestCase):
    setUpClass=classmethod(fixture.WebsiteIngress.setUpClass.__func__)
    tearDownClass=classmethod(fixture.WebsiteIngress.tearDownClass.__func__)
    setUp=fixture.WebsiteIngress.setUp
    order=fixture.WebsiteIngress.order
    action=fixture.WebsiteIngress.action
    new=fixture.WebsiteIngress.new
    pay=fixture.WebsiteIngress.pay
    license=fixture.WebsiteIngress.license
    device=fixture.WebsiteIngress.device
    config=fixture.WebsiteIngress.config
    update=fixture.WebsiteIngress.update
    prepare=fixture.WebsiteIngress.prepare
    request=fixture.WebsiteIngress.request
    provision=fixture.WebsiteIngress.provision
    job=fixture.WebsiteIngress.job
    row=fixture.WebsiteIngress.row
    settled=fixture.WebsiteIngress.settled
    def call(self,d,nonce=None):
        return base.Client(self.base).call('/api/client/device/network-status',{'nonce':nonce or str(uuid.uuid4())},headers={'Authorization':'Bearer '+d['deviceToken']})
    def feed(self,d):
        nonce=str(uuid.uuid4());code,r=self.call(d,nonce);self.assertEqual(code,200,r);env=r['data'];raw=base64.b64decode(env['payload'])
        key=app.client_authority.public_key(app.DATA);load_pem_public_key(key.encode()).verify(base64.b64decode(env['signature']),raw)
        f=json.loads(raw);self.assertEqual(f['nonce'],nonce);self.assertEqual(f['deviceId'],d['deviceId']);self.assertEqual(f['topic'],'device-network');self.assertEqual(f['expiresAt']-f['issuedAt'],30000)
        probe=os.environ.get('CHENGLU_NETWORK_PROBE')
        if probe and len(f['items'])==1:
            with tempfile.TemporaryDirectory() as folder:
                path=Path(folder)/'feed.json';path.write_text(json.dumps({'envelope':env,'key':key,'device':d['deviceId'],'nonce':nonce,'mode':'website-managed','now':f['issuedAt']}))
                run=subprocess.run([probe,str(path)],capture_output=True,text=True,timeout=10);self.assertEqual(run.returncode,0,run.stderr);self.assertIn('PASS actual upstream',run.stdout)
        return f
    def test_measured_feed_is_signed_owned_and_contains_no_credentials(self):
        i,l,d,j,p=self.provision();_,_,other=self.prepare()
        f=self.feed(d);self.assertEqual(f['licenseId'],l['id']);self.assertEqual(len(f['items']),1)
        row=f['items'][0];self.assertEqual(row['id'],j['id']);self.assertEqual(row['state'],'active');self.assertEqual(row['expectedIPv4'],'8.8.4.4');self.assertTrue(row['testOnly']);self.assertEqual(row['usage']['uploadBytes'],0)
        self.assertEqual(self.feed(other)['items'],[])
        self.assertEqual(row['diagnostics']['entryExit']['state'],'same-host')
        self.assertEqual(row['diagnostics']['exitTarget']['state'],'unknown')
        raw=json.dumps(f)
        for secret in [p['password'],p['username'],d['deviceToken'],'provider','secret','request_key','config_hash','directory']:
            self.assertNotIn(secret,raw)
    def test_stale_meter_is_unknown_and_not_removed_from_display(self):
        _,_,d,j,_=self.provision()
        with app.connect() as c:c.execute('UPDATE ingress_jobs SET checked=? WHERE id=?',(int(time.time()*1000)-16000,j['id']))
        self.assertEqual(self.config(d)['exits'],[])
        r=self.feed(d)['items'][0];self.assertEqual(r['state'],'unknown')
        for k in ['checkedAt','usage','connections','enabled','leaseExpiresAt']:self.assertIsNone(r[k])
    def test_diagnostics_are_signed_sanitized_and_never_change_access(self):
        _,_,d,j,_=self.provision();now=int(time.time()*1000)
        with app.connect() as c:
            receipt=json.loads(c.execute('SELECT receipt FROM ingress_jobs WHERE id=?',(j['id'],)).fetchone()['receipt'])
            receipt['diagnostics']={'clientEntry':{'state':'observed','measuredAt':now},'entryExit':{'state':'same-host','measuredAt':now},'exitTarget':{'state':'http-denied','httpStatus':403,'measuredAt':now,'body':'PRIVATE_DIAGNOSTIC'}}
            c.execute('UPDATE ingress_jobs SET receipt=? WHERE id=?',(json.dumps(receipt),j['id']))
        row=self.feed(d)['items'][0]
        self.assertEqual(row['state'],'active');self.assertEqual(row['diagnostics']['exitTarget']['state'],'http-denied')
        self.assertNotIn('PRIVATE_DIAGNOSTIC',json.dumps(row));self.assertEqual(len(self.config(d)['exits']),1)
        record=self.row(j)
        raw=fixture.ingress.control(self.cfg,{'action':'status','username':record['username']})
        raw['diagnostics']=receipt['diagnostics']
        projected=fixture.ingress.validate_receipt(record,raw,fixture.ingress.stamp())
        self.assertEqual(projected['diagnostics']['exitTarget']['state'],'http-denied')
        self.assertNotIn('PRIVATE_DIAGNOSTIC',json.dumps(projected))
        with app.connect() as c:c.execute('UPDATE ingress_jobs SET checked=? WHERE id=?',(now-16000,j['id']))
        self.assertEqual(self.feed(d)['items'][0]['diagnostics']['exitTarget']['state'],'unknown')
    def test_fixed_upstream_states_survive_device_signing_without_changing_entitlement(self):
        _,_,d,j,_=self.provision();now=int(time.time()*1000)
        for state in ('upstream-connected','upstream-denied','upstream-tls-failed','upstream-connect-failed','upstream-timeout'):
            with app.connect() as c:
                receipt=json.loads(c.execute('SELECT receipt FROM ingress_jobs WHERE id=?',(j['id'],)).fetchone()['receipt'])
                receipt['diagnostics']={'clientEntry':{'state':'unknown','measuredAt':None},'entryExit':{'state':state,'measuredAt':now,'password':'PRIVATE'},'exitTarget':{'state':'upstream-unavailable','measuredAt':now}}
                c.execute('UPDATE ingress_jobs SET receipt=? WHERE id=?',(json.dumps(receipt),j['id']))
            row=self.feed(d)['items'][0]
            self.assertEqual(row['state'],'active');self.assertEqual(row['diagnostics']['entryExit']['state'],state)
            self.assertEqual(row['diagnostics']['exitTarget']['state'],'upstream-unavailable');self.assertNotIn('PRIVATE',json.dumps(row))

    def test_cancel_pending_and_stopped_remain_visible_after_config_removal(self):
        _,_,d,j,_=self.provision()
        self.assertEqual(self.admin.call('/api/admin/network/ingress/cancel',{'id':j['id'],'confirmed':True})[0],200)
        r=self.feed(d)['items'][0];self.assertEqual(r['entitlement'],'revoked');self.assertNotEqual(r['state'],'stopped')
        self.settled(j);self.assertEqual(self.config(d)['exits'],[])
        r=self.feed(d)['items'][0];self.assertEqual(r['state'],'stopped');self.assertFalse(r['enabled']);self.assertEqual(r['connections'],0);self.assertIsNone(r['expectedIPv4'])
    def test_auth_ban_revocation_and_invalid_nonce(self):
        _,l,d=self.prepare()
        for nonce in ['bad',123,{},'']:
            code,_=base.Client(self.base).call('/api/client/device/network-status',{'nonce':nonce},headers={'Authorization':'Bearer '+d['deviceToken']});self.assertEqual(code,400)
        self.assertEqual(self.call({'deviceToken':'invalid'})[0],401)
        with app.connect() as c:
            owner=c.execute('SELECT user_id FROM client_licenses WHERE id=?',(l['id'],)).fetchone()[0];c.execute('INSERT OR REPLACE INTO client_customer_status(user_id,banned) VALUES(?,1)',(owner,))
        self.assertEqual(self.call(d)[0],403)
        with app.connect() as c:c.execute('DELETE FROM client_customer_status WHERE user_id=?',(owner,));c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(d['deviceId'],))
        self.assertEqual(self.call(d)[0],403)
    def test_network_expiry_keeps_readonly_status_software_expiry_denies(self):
        i,l,d,j,_=self.provision()
        with app.connect() as c:c.execute("UPDATE order_components SET expires=? WHERE order_id=? AND kind='network'",(int(time.time())-1,i))
        self.assertEqual(self.feed(d)['items'][0]['entitlement'],'expired')
        with app.connect() as c:c.execute('UPDATE client_licenses SET expires=? WHERE id=?',(int(time.time())-1,l['id']))
        self.assertEqual(self.call(d)[0],403)
    def test_manual_assignment_never_fakes_controller_usage(self):
        _,l,d=self.prepare()
        e={'id':str(uuid.uuid4()),'name':'Manual fixture','expectedIPv4':'8.8.4.4','testOnly':True,'provider':{'proxies':[{'name':'entry','type':'http','server':'127.0.0.1','port':31000,'username':'fixture-user','password':'fixture-password'}]}}
        with app.connect() as c:
            row=c.execute('SELECT * FROM client_licenses WHERE id=?',(l['id'],)).fetchone();v=app.client_authority._open(app.DATA,l['id'],row['secret']);v['exits']=[e];c.execute('UPDATE client_licenses SET secret=? WHERE id=?',(app.client_authority._seal(app.DATA,l['id'],v),l['id']))
        r=self.feed(d)['items'][0];self.assertEqual(r['state'],'not-connected');self.assertIsNone(r['usage']);self.assertEqual(r['policy'],fixture.POLICY)
