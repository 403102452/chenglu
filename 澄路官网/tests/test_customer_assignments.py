import os,time,uuid,unittest,json,tempfile,subprocess
from pathlib import Path
from unittest.mock import patch
import test_workflow as base
import test_client_authority as authority
app=base.app

class CustomerAssignments(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    paid=authority.ClientAuthority.paid
    activate=authority.ClientAuthority.activate
    call_device=authority.ClientAuthority.call_device
    def setUp(self):
        self.env=patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'1'});self.env.start()
        with app.connect() as c:c.execute('DELETE FROM rate_limits')
        self.uid=self.customer.call('/api/me')[1]['user']['id']
    def tearDown(self):self.env.stop()
    def stock(self):
        ident='A'+uuid.uuid4().hex;batch='B'+uuid.uuid4().hex
        with app.connect() as c:
            c.execute('INSERT INTO mailbox_batches VALUES(?,?,?,?)',(batch,'example.test','claude',app.now()))
            c.execute('INSERT INTO account_inventory(id,batch_id,email,product_id,status,expires_at,created_at) VALUES(?,?,?,?,?,?,?)',(ident,batch,ident+'@example.test','claude','ready',app.now()+86400,app.now()))
        code,r=self.admin.call('/api/admin/accounts/credentials',{'id':ident,'version':0,'session_key':'isolated-fixture','client_login':True,'confirmed':True,'password':'Test-admin-93751'})
        self.assertEqual(code,200,r)
        return ident
    def payload(self,l,a):return {'user_id':self.uid,'license_id':l['id'],'account_id':a,'version':1}
    def test_assign_client_receipt_and_other_user_isolation(self):
        _,l=self.paid();_,d=self.activate(l);a=self.stock();p=self.payload(l,a)
        self.assertEqual(self.admin.call('/api/admin/customer-assignments',p)[0],200)
        code,r=self.call_device(d,'ai-accounts');self.assertEqual(code,200,r)
        self.assertEqual([x['id'] for x in r['data']['accounts']],[a])
        overview=self.admin.call('/api/admin/customer-assignments')[1]
        self.assertTrue(next(x for x in overview['accounts'] if x['id']==a)['received_at'])
        self.assertEqual(self.other.call('/api/admin/customer-assignments')[0],403)
        self.assertEqual(self.other.call('/api/client/device/ai-accounts',None,{'Authorization':'Bearer '+'x'*43})[0],401)
        self.assertNotIn('isolated-fixture',str(r)+str(overview))
    def test_real_gateway_forwards_only_bound_accounts(self):
        _,l=self.paid();_,d=self.activate(l);a=self.stock()
        self.assertEqual(self.admin.call('/api/admin/customer-assignments',self.payload(l,a))[0],200)
        _,order=self.other.call('/api/checkout',{'sku':'bundle-pro','request_key':str(uuid.uuid4())})
        with app.connect() as c:c.execute("UPDATE orders SET status='paid' WHERE id=?",(order['id'],))
        _,other_license=self.admin.call('/api/admin/client/licenses',{'order_id':order['id'],'confirmed':True})
        _,code=self.other.call('/api/client/licenses/reveal',{'id':other_license['license']['id'],'password':'Test-other-93751'})
        _,other_device=base.Client(self.base).call('/api/client/activate',{'code':code['code'],'installation':'mac-'+'b'*64,'requestKey':str(uuid.uuid4())})
        self.assertEqual(self.call_device(other_device['data'],'ai-accounts')[1]['data']['accounts'],[])
        with tempfile.TemporaryDirectory() as folder:
            config=Path(folder)/'website-authority.json'
            config.write_text(json.dumps({'origin':self.base,'instanceId':'isolated-unified-test','publicKeyPEM':app.client_authority.public_key(app.DATA),'localTest':True}));config.chmod(0o600)
            project=Path(__file__).resolve().parents[2]/'澄路'
            script="""import {createWebsiteGateway} from './Business/src/website-gateway.mjs';
const g=createWebsiteGateway({folder:process.argv[1],port:0});await new Promise(r=>g.server.listen(0,'127.0.0.1',r));
try{const origin='http://127.0.0.1:'+g.server.address().port;
const list=await fetch(origin+'/api/device/ai-accounts',{headers:{Authorization:'Bearer '+process.argv[2]}}).then(r=>r.json());
const admin=await fetch(origin+'/api/admin');console.log(JSON.stringify({list,adminStatus:admin.status}));
}finally{g.server.closeAllConnections();await new Promise(r=>g.server.close(r));}"""
            result=subprocess.run([str(project/'Resources/node'),'--input-type=module','-e',script,folder,d['deviceToken']],cwd=project,check=True,text=True,capture_output=True)
            value=json.loads(result.stdout);self.assertEqual(value['adminStatus'],404);self.assertEqual(value['list']['data']['accounts'][0]['id'],a)

    def test_cross_user_csrf_stale_and_duplicate(self):
        _,l=self.paid();a=self.stock();p=self.payload(l,a)
        other_id=self.other.call('/api/me')[1]['user']['id']
        self.assertNotEqual(self.admin.call('/api/admin/customer-assignments',dict(p,user_id=other_id))[0],200)
        self.assertEqual(self.admin.call('/api/admin/customer-assignments',p,{'X-CSRF-Token':'bad'})[0],403)
        self.assertEqual(self.customer.call('/api/admin/customer-assignments',p)[0],403)
        self.assertEqual(self.admin.call('/api/admin/customer-assignments',dict(p,version=0))[0],409)
        self.assertEqual(self.admin.call('/api/admin/customer-assignments',p)[0],200)
        self.assertTrue(self.admin.call('/api/admin/customer-assignments',p)[1]['duplicate'])
        _,l2=self.paid();self.assertEqual(self.admin.call('/api/admin/customer-assignments',self.payload(l2,a))[0],409)
    def test_disabled_expired_and_refund_rejected(self):
        order,l=self.paid();a=self.stock();p=self.payload(l,a)
        for state in ('refund_requested','refunded','cancelled'):
            with app.connect() as c:c.execute('UPDATE orders SET status=? WHERE id=?',(state,order))
            self.assertNotEqual(self.admin.call('/api/admin/customer-assignments',p)[0],200)
        with app.connect() as c:
            c.execute("UPDATE orders SET status='paid' WHERE id=?",(order,));c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(app.now()-1,a))
        self.assertEqual(self.admin.call('/api/admin/customer-assignments',p)[0],409)
    def test_existing_account_cannot_be_overwritten(self):
        _,l=self.paid();a=self.stock();b=self.stock()
        self.assertEqual(self.admin.call('/api/admin/customer-assignments',self.payload(l,a))[0],200)
        self.assertEqual(self.admin.call('/api/admin/customer-assignments',self.payload(l,b))[0],409)
    def test_disabled_account_stops_native_access(self):
        _,l=self.paid();_,d=self.activate(l);a=self.stock()
        self.admin.call('/api/admin/customer-assignments',self.payload(l,a))
        with app.connect() as c:c.execute("UPDATE account_inventory SET status='disabled',version=version+1 WHERE id=?",(a,))
        code,r=self.call_device(d,'ai-accounts');self.assertEqual(code,200,r)
        self.assertFalse(any(x['state']=='assigned' for x in r['data']['accounts']))
        self.assertEqual(self.call_device(d,'ai-accounts/login/start',{'accountId':a,'kind':'login'})[0],403)
    def test_admin_page_serves_assignment_script(self):
        import urllib.request
        with urllib.request.urlopen(self.base+'/customer-assignments-ui.js') as r:
            self.assertIn('javascript',r.headers['Content-Type'])
            self.assertIn('data-customer-assign',r.read().decode())

    def test_pending_and_unprepared_stock_not_offered(self):
        a=self.stock()
        with app.connect() as c:c.execute('UPDATE account_credentials SET client_login=0 WHERE account_id=?',(a,))
        r=self.admin.call('/api/admin/customer-assignments')[1]
        self.assertFalse(next(x for x in r['accounts'] if x['id']==a)['can_assign'])

if __name__=='__main__':unittest.main()
