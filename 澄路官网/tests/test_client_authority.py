import json,os,time,unittest,uuid,base64,subprocess,tempfile,sys
from pathlib import Path
from unittest.mock import patch
import test_workflow as base
app=base.app

class ClientAuthority(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    def setUp(self):
        self.env=patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'1'});self.env.start()
        with app.connect() as c:c.execute('DELETE FROM rate_limits')
    def tearDown(self):self.env.stop()
    def paid(self):
        code,r=self.customer.call('/api/checkout',{'sku':'bundle-pro','quantity':1,'request_key':str(uuid.uuid4())});self.assertEqual(code,200,r)
        ident=r['id']
        with app.connect() as c:c.execute("UPDATE orders SET status='paid' WHERE id=?",(ident,))
        code,r=self.admin.call('/api/admin/client/licenses',{'order_id':ident,'confirmed':True});self.assertEqual(code,200,r)
        return ident,r['license']
    def activate(self,l):
        code,r=self.customer.call('/api/client/licenses/reveal',{'id':l['id'],'password':'Test-customer-93751'});self.assertEqual(code,200,r)
        payload={'code':r['code'],'installation':'mac-'+'a'*64,'requestKey':str(uuid.uuid4())}
        code,r=base.Client(self.base).call('/api/client/activate',payload);self.assertEqual(code,200,r)
        return payload,r['data']
    def call_device(self,d,path='config',data=None):return base.Client(self.base).call('/api/client/device/'+path,data,{'Authorization':'Bearer '+d['deviceToken']})
    def test_unpaid_non_owner_csrf_and_disabled(self):
        code,r=self.customer.call('/api/checkout',{'sku':'bundle-pro','request_key':str(uuid.uuid4())})
        p={'order_id':r['id'],'confirmed':True};self.assertEqual(self.admin.call('/api/admin/client/licenses',p)[0],409)
        self.assertEqual(self.customer.call('/api/admin/client/licenses',p)[0],403)
        self.assertEqual(self.admin.call('/api/admin/client/licenses',p,{'X-CSRF-Token':'bad'})[0],403)
        with patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'0'}):self.assertEqual(self.customer.call('/api/client/licenses')[0],503)
    def test_paid_activation_signature_idempotency_and_single_machine(self):
        order,l=self.paid();self.assertEqual(self.admin.call('/api/admin/client/licenses',{'order_id':order,'confirmed':True})[1]['license']['id'],l['id'])
        self.assertEqual(self.other.call('/api/client/licenses/reveal',{'id':l['id'],'password':'Test-other-93751'})[0],403)
        p,d=self.activate(l);self.assertEqual(base.Client(self.base).call('/api/client/activate',p)[1]['data'],d)
        p['installation']='mac-'+'b'*64;self.assertEqual(base.Client(self.base).call('/api/client/activate',p)[0],409)
        code,r=self.call_device(d);self.assertEqual(code,200,r)
        env=r['data'];from cryptography.hazmat.primitives.serialization import load_pem_public_key
        load_pem_public_key(app.client_authority.public_key(app.DATA).encode()).verify(base64.b64decode(env['signature']),base64.b64decode(env['payload']))
        payload=json.loads(base64.b64decode(env['payload']));self.assertEqual(payload['mode'],'website-managed');self.assertEqual(payload['deviceId'],d['deviceId']);self.assertLessEqual(payload['expiresAt']-payload['issuedAt'],300000)
        self.assertEqual(self.call_device(d,'preparation',{'nonce':str(uuid.uuid4())})[0],200)
    def test_native_uppercase_nonce_echo(self):
        _,license=self.paid();_,device=self.activate(license)
        for path in ('preparation','notifications','network-status'):
            nonce=str(uuid.uuid4()).upper()
            code,response=self.call_device(device,path,{'nonce':nonce})
            self.assertEqual(code,200,response)
            envelope=response['data'];payload=json.loads(base64.b64decode(envelope['payload']))
            self.assertEqual(payload['nonce'],nonce)
            self.assertEqual(self.call_device(device,path,{'nonce':'not-a-uuid'})[0],400)
    def test_saved_binding_restores_without_code_and_attests_original_machine(self):
        _,license=self.paid();request,device=self.activate(license)
        nonce=str(uuid.uuid4()).upper()
        for _ in range(2):
            code,response=self.call_device(device,'preparation',{'nonce':nonce,'installation':request['installation']})
            self.assertEqual(code,200,response)
            envelope=response['data'];raw=base64.b64decode(envelope['payload'])
            from cryptography.hazmat.primitives.serialization import load_pem_public_key
            load_pem_public_key(app.client_authority.public_key(app.DATA).encode()).verify(base64.b64decode(envelope['signature']),raw)
            payload=json.loads(raw)
            self.assertEqual(payload['installation'],request['installation'])
            self.assertEqual(payload['nonce'],nonce)
            self.assertEqual(payload['deviceId'],device['deviceId'])
        for installation in ('mac-'+'b'*64,'invalid',123):
            self.assertEqual(self.call_device(device,'preparation',{'nonce':nonce,'installation':installation})[0],403)
        self.assertEqual(base.Client(self.base).call('/api/client/activate',dict(request,installation='mac-'+'b'*64,requestKey=str(uuid.uuid4())))[0],409)

    def test_refund_expiry_and_restore_do_not_create_local_entitlement(self):
        order,l=self.paid();p,d=self.activate(l)
        for state in ('refund_requested','refunded','cancelled'):
            with app.connect() as c:c.execute('UPDATE orders SET status=? WHERE id=?',(state,order))
            self.assertEqual(self.call_device(d)[0],403)
        with app.connect() as c:
            c.execute("UPDATE orders SET status='paid' WHERE id=?",(order,));c.execute('UPDATE client_licenses SET expires=? WHERE id=?',(int(time.time())-1,l['id']))
        self.assertEqual(self.call_device(d)[0],403)
    def test_exit_isolation_and_recovery(self):
        order,l=self.paid();_,d=self.activate(l)
        exits=[{'name':'isolated fixture','expectedIPv4':'8.8.4.4','provider':{'proxies':[{'name':'fixture','type':'http','server':'example.test','port':3128,'username':'fixture-user','password':'fixture-password'}]}}]
        code,r=self.admin.call('/api/admin/client/licenses/update',{'id':l['id'],'revision':1,'action':'exits','exits':exits,'confirmed':True});self.assertEqual(code,200,r)
        _,other=self.paid();self.assertEqual(self.admin.call('/api/admin/client/licenses/update',{'id':other['id'],'revision':1,'action':'exits','exits':exits,'confirmed':True})[0],409)
        code,r=self.admin.call('/api/admin/client/licenses/update',{'id':l['id'],'revision':2,'action':'recover','confirmed':True});self.assertEqual(code,200,r);self.assertEqual(self.call_device(d)[0],401)
        self.assertNotIn('fixture-password',json.dumps(self.admin.call('/api/admin/client/licenses')[1]))
    def test_usage_idempotency_and_no_cross_license(self):
        _,l=self.paid();_,d=self.activate(l);p={'sessionId':'session-fixture','day':'2026-12-04','licenseId':l['id'],'upload':100,'download':200}
        for _ in range(2):self.assertEqual(self.call_device(d,'usage',p)[0],200)
        with app.connect() as c:self.assertEqual(c.execute('SELECT SUM(upload) FROM client_usage WHERE device_id=?',(d['deviceId'],)).fetchone()[0],100)
        p['licenseId']=str(uuid.uuid4());self.assertEqual(self.call_device(d,'usage',p)[0],400)
    def test_software_delivery_requires_license_and_receipt_rechecks_it(self):
        code,r=self.customer.call('/api/checkout',{'sku':'software-lifetime','request_key':str(uuid.uuid4())});self.assertEqual(code,200,r)
        ident=r['id']
        with app.connect() as c:c.execute("UPDATE orders SET status='paid' WHERE id=?",(ident,))
        action='/api/admin/orders/'+ident+'/action'
        payload={'action':'deliver','version':1,'delivery':'isolated software fixture'}
        self.assertEqual(self.admin.call(action,payload)[0],409)
        code,r=self.admin.call('/api/admin/client/licenses',{'order_id':ident,'confirmed':True});self.assertEqual(code,200,r);l=r['license']
        code,r=self.admin.call(action,payload);self.assertEqual(code,200,r)
        self.assertEqual(self.admin.call('/api/admin/client/licenses/update',{'id':l['id'],'revision':1,'action':'disable'})[0],200)
        self.assertEqual(self.customer.call('/api/orders/'+ident+'/action',{'action':'confirm_receipt','version':r['order']['version']})[0],403)
    def test_bundle_delivery_requires_exit_and_production_requires_authority(self):
        order,l=self.paid()
        with app.connect() as c:
            row=c.execute('SELECT * FROM orders WHERE id=?',(order,)).fetchone()
            with self.assertRaises(app.operations.OpsError):app.client_authority.delivery_check(c,row,app.DATA)
            with patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'0','CHENGLU_PRODUCTION':'1'}):
                with self.assertRaises(app.operations.OpsError):app.client_authority.delivery_check(c,row,app.DATA)
    def test_key_loss_never_silently_reissues_signer(self):
        _,l=self.paid();path=app.DATA/'account-vault.key';key=path.read_bytes();path.unlink()
        try:
            with self.assertRaises(app.operations.OpsError):app.initialize()
        finally:path.write_bytes(key);path.chmod(0o600)
    def test_backup_restores_authority_and_rejects_wrong_key(self):
        sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'));import database_admin
        _,l=self.paid();_,d=self.activate(l)
        with tempfile.TemporaryDirectory() as folder:
            backup=Path(folder)/'authority.sqlite3';database_admin.backup_database(app.DB,backup)
            self.assertTrue(Path(str(backup)+'.vault-key').exists())
            database_admin.restore_database(backup,Path(folder)/'restored')
            self.assertEqual(app.client_authority.public_key(Path(folder)/'restored'),app.client_authority.public_key(app.DATA))
            path=app.DATA/'account-vault.key';original=path.read_bytes()
            try:
                path.write_bytes(os.urandom(32))
                with self.assertRaises(database_admin.RecoveryError):database_admin.backup_database(app.DB,Path(folder)/'wrong.sqlite3')
            finally:path.write_bytes(original)
    def test_reputation_unconfigured_never_passes_and_is_scoped(self):
        _,l=self.paid();_,d=self.activate(l)
        p={'reportId':str(uuid.uuid4()),'sourceDigest':'0'*64,'ip':'1.1.1.1'}
        self.assertEqual(self.call_device(d,'reputation',p)[0],403)
        import client_reputation
        self.assertEqual(client_reputation.evaluate({'success':True,'fraud_score':0},'1.1.1.1')['verdict'],'unknown')
        raw={'success':True,'fraud_score':10,'country_code':'US','request_id':'fixture','timezone':'America/New_York',**{k:False for k in ('tor','active_tor','recent_abuse','bot_status','proxy','vpn')}}
        self.assertEqual(client_reputation.evaluate(raw,'1.1.1.1')['verdict'],'passed');raw['recent_abuse']=True
        self.assertEqual(client_reputation.evaluate(raw,'1.1.1.1')['verdict'],'excluded')
    def test_self_supplied_screening_is_signed_and_does_not_grant_managed_exit(self):
        _,l=self.paid();_,d=self.activate(l)
        p={'reportId':str(uuid.uuid4()),'sourceDigest':'a'*64,'ip':'8.8.8.8'}
        evidence={'verdict':'passed','reason':'isolated fixture','country':'US'}
        with patch('client_reputation.lookup',return_value=evidence) as lookup:
            code,r=self.call_device(d,'screening-reputation',p);self.assertEqual(code,200,r);lookup.assert_called_once_with('8.8.8.8')
        envelope=r['data'];raw=base64.b64decode(envelope['payload'])
        from cryptography.hazmat.primitives.serialization import load_pem_public_key
        load_pem_public_key(app.client_authority.public_key(app.DATA).encode()).verify(base64.b64decode(envelope['signature']),raw)
        value=json.loads(raw);self.assertEqual(value['deviceId'],d['deviceId']);self.assertEqual(value['reportId'],p['reportId']);self.assertEqual(value['sourceDigest'],p['sourceDigest']);self.assertEqual(value['ip'],p['ip']);self.assertEqual(value['expiresAt']-value['issuedAt'],86400000)
        self.assertEqual(self.call_device(d,'reputation',p)[0],403)
        _,config=self.call_device(d);self.assertEqual(json.loads(base64.b64decode(config['data']['payload']))['exits'],[])

    def test_screening_rejects_private_input_before_ipqs_and_preserves_unknown(self):
        _,l=self.paid();_,d=self.activate(l)
        p={'reportId':str(uuid.uuid4()),'sourceDigest':'a'*64,'ip':'8.8.8.8'}
        with patch('client_reputation.lookup',return_value={'verdict':'unknown','reason':'unconfigured'}) as lookup:
            for ip in ('127.0.0.1','192.168.1.1','::1','8.8.8.8/path','100.64.0.1'):
                self.assertEqual(self.call_device(d,'screening-reputation',dict(p,ip=ip))[0],400)
            lookup.assert_not_called()
            code,r=self.call_device(d,'screening-reputation',p);self.assertEqual(code,200,r)
            value=json.loads(base64.b64decode(r['data']['payload']));self.assertEqual(value['verdict'],'unknown');self.assertEqual(value['expiresAt']-value['issuedAt'],30000)

    def test_screening_rechecks_revocation_refund_and_ban_after_external_lookup(self):
        for change in ('refund','revoked','banned','revision'):
            order,l=self.paid();_,d=self.activate(l)
            p={'reportId':str(uuid.uuid4()),'sourceDigest':'b'*64,'ip':'8.8.8.8'}
            def lookup(ip):
                with app.connect() as c:
                    if change=='refund':c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(order,))
                    elif change=='revoked':c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(d['deviceId'],))
                    elif change=='banned':c.execute('INSERT OR REPLACE INTO client_customer_status(user_id,banned) SELECT user_id,1 FROM client_licenses WHERE id=?',(l['id'],))
                    else:c.execute('UPDATE client_licenses SET revision=revision+1 WHERE id=?',(l['id'],))
                return {'verdict':'passed','reason':'fixture'}
            try:
                with patch('client_reputation.lookup',side_effect=lookup):self.assertEqual(self.call_device(d,'screening-reputation',p)[0],409 if change=='revision' else 403)
            finally:
                with app.connect() as c:c.execute('DELETE FROM client_customer_status')

    def test_screening_rate_limit_is_shared_with_managed_reputation(self):
        _,l=self.paid();_,d=self.activate(l);p={'reportId':str(uuid.uuid4()),'sourceDigest':'a'*64,'ip':'8.8.8.8'}
        with patch('client_reputation.lookup',return_value={'verdict':'unknown','reason':'fixture'}) as lookup:
            for _ in range(12):self.assertEqual(self.call_device(d,'screening-reputation',p)[0],200)
            self.assertEqual(self.call_device(d,'screening-reputation',p)[0],429);self.assertEqual(self.call_device(d,'reputation',p)[0],429);self.assertEqual(lookup.call_count,12)

    def test_paid_renewal_is_idempotent_and_refund_suspends_extension(self):
        order,l=self.paid();_,d=self.activate(l)
        with app.connect() as c:c.execute("UPDATE orders SET status='delivered' WHERE id=?",(order,))
        code,r=self.customer.call('/api/checkout',{'sku':'renew-pro-month','renewal_of':order,'request_key':str(uuid.uuid4())});self.assertEqual(code,200,r)
        renewal=r['id'];payload={'id':l['id'],'revision':1,'action':'renew','order_id':renewal}
        self.assertEqual(self.admin.call('/api/admin/client/licenses/update',payload)[0],409)
        with app.connect() as c:c.execute("UPDATE orders SET status='paid' WHERE id=?",(renewal,))
        code,r=self.admin.call('/api/admin/client/licenses/update',payload);self.assertEqual(code,200,r);self.assertEqual(r['license']['expires'],l['expires']+30*86400)
        payload['revision']=2;self.assertEqual(self.admin.call('/api/admin/client/licenses/update',payload)[0],409)
        with app.connect() as c:c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(renewal,))
        self.assertEqual(self.call_device(d)[0],403)
    def test_real_gateway_to_website_and_swift_signature_contract(self):
        root=Path(__file__).resolve().parents[2]/'澄路'
        probe=Path(os.environ.get('CHENGLU_WEBSITE_SWIFT_PROBE',str(root/'.build/website-authority-probe')))
        if not probe.is_file():self.skipTest('先运行澄路/scripts/test-website-authority.sh 构建原生验签探针')
        order,l=self.paid()
        code,r=self.customer.call('/api/client/licenses/reveal',{'id':l['id'],'password':'Test-customer-93751'});self.assertEqual(code,200,r)
        root=Path(__file__).resolve().parents[2]/'澄路';node=root/'Resources/node';gateway=root/'Business/src/website-gateway.mjs'
        with tempfile.TemporaryDirectory() as folder:
            config={'origin':self.base,'publicKeyPEM':app.client_authority.public_key(app.DATA),'instanceId':str(uuid.uuid4()),'localTest':True}
            file=Path(folder)/'website-authority.json';file.write_text(json.dumps(config));file.chmod(0o600)
            script="const {createWebsiteGateway}=await import(process.argv[1]);const a=createWebsiteGateway({folder:process.argv[2]});a.server.listen(0,'127.0.0.1',()=>console.log(a.server.address().port));process.on('SIGTERM',()=>a.server.close(()=>process.exit(0)));"
            process=subprocess.Popen([str(node),'--input-type=module','-e',script,gateway.as_uri(),folder],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
            try:
                port=process.stdout.readline().strip();self.assertTrue(port.isdigit());g=base.Client('http://127.0.0.1:'+port)
                code,result=g.call('/api/devices/activate',{'code':r['code'],'installation':'mac-'+'c'*64,'requestKey':str(uuid.uuid4())});self.assertEqual(code,200,result)
                d=result['data'];headers={'Authorization':'Bearer '+d['deviceToken']};nonce=str(uuid.uuid4())
                fixture={'publicKeyPEM':config['publicKeyPEM'],'deviceID':d['deviceId'],'nonce':nonce}
                for path in ('config','preparation','notifications'):
                    code,value=g.call('/api/device/'+path,None if path=='config' else {'nonce':nonce},headers);self.assertEqual(code,200,value);fixture[path]=value['data']
                f=Path(folder)/'signatures.json';f.write_text(json.dumps(fixture));f.chmod(0o600)
                verified=subprocess.run([str(probe),str(f)],capture_output=True,text=True,timeout=30);self.assertEqual(verified.returncode,0,verified.stderr)
                with app.connect() as c:c.execute("UPDATE orders SET status='refunded' WHERE id=?",(order,))
                self.assertEqual(g.call('/api/device/config',None,headers)[0],403)
                self.assertEqual(g.call('/api/sandbox/pay',{})[0],404)
            finally:
                process.terminate();process.wait(timeout=5);process.stdout.close()

if __name__=='__main__':unittest.main(verbosity=2)
