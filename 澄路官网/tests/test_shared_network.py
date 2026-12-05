"""Only isolated SQLite/HTTP fixtures; never contacts an ingress or changes networking."""
import copy,json,time,unittest,uuid
import test_client_authority as authority_tests
app=authority_tests.app
from operations import OpsError

class SharedNetwork(unittest.TestCase):
    setUpClass=classmethod(authority_tests.ClientAuthority.setUpClass.__func__)
    tearDownClass=classmethod(authority_tests.ClientAuthority.tearDownClass.__func__)
    setUp=authority_tests.ClientAuthority.setUp
    tearDown=authority_tests.ClientAuthority.tearDown
    paid=authority_tests.ClientAuthority.paid
    activate=authority_tests.ClientAuthority.activate
    call_device=authority_tests.ClientAuthority.call_device

    def exits(self,tag=None,ip='8.8.4.4',count=1):
        tag=tag or str(uuid.uuid4())
        return [{'name':'shared fixed IP','expectedIPv4':ip,'provider':{'proxies':[
            {'name':'route-'+str(n),'type':'http','server':'entry.example.test','port':3128,
             'username':tag+'-'+str(n),'password':'fixture-'+tag+'-'+str(n)} for n in range(count)]}}]
    def update(self,l,exits):
        return self.admin.call('/api/admin/client/licenses/update',dict(id=l['id'],revision=l['revision'],action='exits',exits=exits,confirmed=True))
    def assign(self,exits=None):
        _,l=self.paid();_,d=self.activate(l);exits=exits or self.exits()
        code,r=self.update(l,exits);self.assertEqual(code,200,r)
        return r['license'],d,exits
    def config(self,d):
        import base64
        code,r=self.call_device(d);self.assertEqual(code,200,r)
        return json.loads(base64.b64decode(r['data']['payload']))['exits']
    def tasks(self,l):
        with app.connect() as c:return [dict(t) for t in c.execute("SELECT * FROM upstream_tasks WHERE license_id=? AND kind='network'",(l['id'],))]

    def test_shared_ip_independent_credentials_and_device_config(self):
        a,da,ea=self.assign();b,db,eb=self.assign()
        self.assertEqual(self.config(da)[0]['expectedIPv4'],self.config(db)[0]['expectedIPv4'])
        self.assertEqual(self.config(da)[0]['provider'],ea[0]['provider'])
        self.assertEqual(self.config(db)[0]['provider'],eb[0]['provider'])
        self.assertNotIn(ea[0]['provider']['proxies'][0]['password'],json.dumps(self.config(db)))

    def test_same_credential_rejected_despite_ip_endpoint_protocol_and_name_changes(self):
        _,_,exits=self.assign();_,other=self.paid()
        changed=copy.deepcopy(exits);changed[0]['expectedIPv4']='9.9.9.9'
        p=changed[0]['provider']['proxies'][0]
        p.update(name='renamed',server='alias.example.test',port=8443,type='socks5',tls=True,udp=False)
        self.assertEqual(self.update(other,changed)[0],409)
        self.assertEqual(self.tasks(other),[])

    def test_partial_overlap_in_multiple_routes_is_rejected(self):
        _,_,exits=self.assign(self.exits(count=2));_,other=self.paid()
        changed=self.exits();changed[0]['provider']['proxies']+=exits[0]['provider']['proxies'][1:]
        self.assertEqual(self.update(other,changed)[0],409)

    def test_same_endpoint_principal_different_password_not_independent(self):
        _,_,exits=self.assign();_,other=self.paid();changed=copy.deepcopy(exits)
        p=changed[0]['provider']['proxies'][0];p['password']='rotated-test-password';p['server']=p['server'].upper()+'.'
        self.assertEqual(self.update(other,changed)[0],409)

    def test_revoke_one_does_not_remove_other_and_third_can_share(self):
        a,da,ea=self.assign();b,db,eb=self.assign()
        code,r=self.update(a,[]);self.assertEqual(code,200,r)
        self.assertEqual(self.config(da),[]);self.assertEqual(len(self.config(db)),1)
        c,dc,ec=self.assign();self.assertEqual(len(self.config(dc)),1)
        tasks=self.tasks(a);self.assertEqual(len(tasks),1)
        resources=json.loads(tasks[0]['resources']);self.assertEqual(resources[0]['identityVersion'],1)
        self.assertNotIn(ea[0]['provider']['proxies'][0]['password'],tasks[0]['resources'])
        self.assertNotIn(ea[0]['provider']['proxies'][0]['username'],tasks[0]['resources'])
        self.assertEqual(self.tasks(b),[]);self.assertEqual(self.tasks(c),[])
        # Completed upstream work does not permit reselling a known old key.
        with app.connect() as con:con.execute("UPDATE upstream_tasks SET state='completed' WHERE id=?",(tasks[0]['id'],))
        _,other=self.paid();self.assertEqual(self.update(other,ea)[0],409)
        self.assertEqual(len(self.config(db)),1)

    def test_pending_own_revoke_blocks_replacement_without_mutating_revision(self):
        l,d,_=self.assign();code,r=self.update(l,[]);self.assertEqual(code,200,r);l=r['license']
        self.assertEqual(self.update(l,self.exits())[0],409)
        with app.connect() as c:self.assertEqual(c.execute('SELECT revision FROM client_licenses WHERE id=?',(l['id'],)).fetchone()[0],l['revision'])
        self.assertEqual(len(self.tasks(l)),1);self.assertEqual(self.config(d),[])

    def test_in_place_reuse_rejected_before_revocation_side_effect(self):
        l,d,exits=self.assign();self.assertEqual(self.update(l,exits)[0],409)
        self.assertEqual(self.tasks(l),[]);self.assertEqual(len(self.config(d)),1)

    def test_disabled_license_not_a_credential_release(self):
        l,d,exits=self.assign()
        code,r=self.admin.call('/api/admin/client/licenses/update',dict(id=l['id'],revision=l['revision'],action='disable',confirmed=True))
        self.assertEqual(code,200,r);_,other=self.paid();self.assertEqual(self.update(other,exits)[0],409)
        b,db,_=self.assign();self.assertEqual(len(self.config(db)),1)

    def test_legacy_task_hash_preserved_and_unknown_isolation_blocks_same_ip(self):
        l,d,_=self.assign(self.exits(ip='208.67.220.220'));code,r=self.update(l,[]);self.assertEqual(code,200,r)
        task=self.tasks(l)[0];old=json.loads(task['resources'])
        for resource in old:resource.pop('credentials');resource.pop('identityVersion')
        with app.connect() as c:c.execute("UPDATE upstream_tasks SET resources=?,state='completed' WHERE id=?",(json.dumps(old),task['id']))
        _,other=self.paid();self.assertEqual(self.update(other,self.exits(ip='208.67.220.220'))[0],409)
        self.assertEqual(json.loads(self.tasks(l)[0]['resources']),old)
        self.assertEqual(self.update(other,self.exits(ip='1.1.1.1'))[0],200)

    def test_expiry_reconciliation_only_queues_expired_user_once(self):
        a,da,_=self.assign();b,db,_=self.assign()
        with app.connect() as c:
            c.execute('UPDATE client_licenses SET expires=? WHERE id=?',(int(time.time())-1,a['id']))
            self.assertEqual(app.service_lifecycle.reconcile_expired(c,app.DATA),1)
            self.assertEqual(app.service_lifecycle.reconcile_expired(c,app.DATA),0)
        self.assertEqual(self.call_device(da)[0],403)
        self.assertEqual(len(self.config(db)),1);self.assertEqual(len(self.tasks(a)),1);self.assertEqual(self.tasks(b),[])

    def test_concurrent_same_credentials_only_one_license_can_assign(self):
        from concurrent.futures import ThreadPoolExecutor
        _,a=self.paid();_,b=self.paid();exits=self.exits()
        with ThreadPoolExecutor(max_workers=2) as pool:
            results=list(pool.map(lambda l:self.update(l,copy.deepcopy(exits)),[a,b]))
        self.assertEqual(sorted(code for code,_ in results),[200,409])
        with app.connect() as c:
            revisions=[c.execute('SELECT revision FROM client_licenses WHERE id=?',(l['id'],)).fetchone()[0] for l in (a,b)]
        self.assertEqual(sorted(revisions),[1,2])
        self.assertEqual(self.tasks(a)+self.tasks(b),[])

    def test_reputation_and_controller_not_invented_by_assignment(self):
        _,d,_=self.assign();e=self.config(d)[0]
        self.assertNotEqual(e.get('source'),'managed')
        self.assertNotIn('reputationReceipt',e);self.assertNotIn('authority',e)

class CredentialValidation(unittest.TestCase):
    def proxy(self,kind):
        p=dict(name='fixture',type=kind,server='entry.example.test',port=443)
        if kind in ('http','socks5'):p.update(username='test-user',password='test-password')
        elif kind in ('vless','vmess'):p['uuid']='d4977730-0884-4a9c-8e54-603ef211a418'
        else:p['password']='test-password'
        if kind=='ss':p['cipher']='aes-128-gcm'
        return p
    def validate(self,p):app.client_authority.validate_provider({'proxies':[p]})
    def test_protocols_require_real_auth_fields_not_unrelated_fields(self):
        for kind in ('http','socks5','ss','trojan','vmess','vless'):
            p=self.proxy(kind);self.validate(p)
            for key in ('username','password','uuid'):
                changed=copy.deepcopy(p)
                if key in p:changed[key]=' '
                else:changed[key]='irrelevant'
                with self.subTest(kind=kind,key=key),self.assertRaises(OpsError):self.validate(changed)
    def test_uuid_canonical_and_case_insensitive_identity(self):
        p=self.proxy('vless');q=dict(p,type='vmess',uuid=p['uuid'].upper())
        self.validate(q)
        self.assertEqual(app.service_lifecycle.credential_keys(p),app.service_lifecycle.credential_keys(q))
        for value in ('not-a-uuid',p['uuid'].replace('-',''),'{'+p['uuid']+'}'):
            with self.subTest(value=value),self.assertRaises(OpsError):self.validate(dict(p,uuid=value))
    def test_password_protocol_switch_does_not_hide_shared_secret(self):
        a=self.proxy('ss');b=self.proxy('trojan')
        self.assertEqual(app.service_lifecycle.credential_keys(a),app.service_lifecycle.credential_keys(b))

if __name__=='__main__':unittest.main()
