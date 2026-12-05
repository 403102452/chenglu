import base64,json,os,time,unittest,uuid
from unittest.mock import patch
import test_workflow as base
app=base.app

class Lifecycle(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    def setUp(self):
        self.env=patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'1'});self.env.start()
        with app.connect() as c:c.execute('DELETE FROM rate_limits')
    def tearDown(self):self.env.stop()
    def order(self,ident):return next(o for o in self.customer.call('/api/orders')[1]['orders'] if o['id']==ident)
    def action(self,ident,action,admin=False,**extra):
        o=self.order(ident);return (self.admin if admin else self.customer).call('/api/'+('admin/' if admin else '')+'orders/'+ident+'/action',dict(action=action,version=o['version'],**extra))
    def new(self,sku='bundle-pro',renewal_of=None):
        code,r=self.customer.call('/api/checkout',{'sku':sku,'request_key':str(uuid.uuid4()),'renewal_of':renewal_of or ''});self.assertEqual(code,200,r);ident=r['id']
        code,r=self.action(ident,'quote',True,amount_cents=10000,plan='isolated terms',payment_info='test manual receipt');self.assertEqual(code,200,r)
        components={'software':3000,'network':2000,'membership':5000} if sku.startswith('bundle') else {'network':4000,'membership':6000}
        self.assertEqual(self.action(ident,'allocate_components',True,components=components,confirmed=True)[0],200)
        self.assertEqual(self.action(ident,'accept_quote')[0],200)
        return ident
    def pay(self,ident,wallet=False):
        if wallet:
            with app.connect() as c:
                owner=c.execute('SELECT user_id FROM orders WHERE id=?',(ident,)).fetchone()[0];app.operations.ledger(c,owner,10000,'fixture',ident)
            code,r=self.action(ident,'wallet_pay')
        else:
            self.assertEqual(self.action(ident,'payment_report',payment_reference='fixture')[0],200)
            code,r=self.action(ident,'mark_paid',True,note='fixture-'+ident)
        self.assertEqual(code,200,r)
    def license(self,ident):
        code,r=self.admin.call('/api/admin/client/licenses',{'order_id':ident,'confirmed':True});self.assertEqual(code,200,r);return r['license']
    def device(self,l):
        code,r=self.customer.call('/api/client/licenses/reveal',{'id':l['id'],'password':'Test-customer-93751'});self.assertEqual(code,200,r)
        code,r=base.Client(self.base).call('/api/client/activate',{'code':r['code'],'installation':'mac-'+'d'*64,'requestKey':str(uuid.uuid4())});self.assertEqual(code,200,r);return r['data']
    def config(self,d):
        code,r=base.Client(self.base).call('/api/client/device/config',headers={'Authorization':'Bearer '+d['deviceToken']})
        self.assertEqual(code,200,r);return json.loads(base64.b64decode(r['data']['payload']))
    def update(self,l,action,**extra):
        return self.admin.call('/api/admin/client/licenses/update',dict(id=l['id'],revision=l['revision'],action=action,confirmed=True,**extra))
    def exits(self,l,ip='8.8.8.8',secret=None):
        return self.update(l,'exits',exits=[{'name':'fixture','expectedIPv4':ip,'provider':{'proxies':[{'name':'fixture','type':'http','server':'fixture.test','port':3128,'username':secret or str(uuid.uuid4()),'password':secret or str(uuid.uuid4())}]}}])
    def test_allocation_locked_after_payment_and_requires_correct_sum_owner_csrf(self):
        i=self.new();o=self.order(i)
        for client,headers in ((self.other,{}),(self.customer,{}),(self.admin,{'X-CSRF-Token':'wrong'})):
            self.assertIn(client.call('/api/admin/orders/'+i+'/action',{'action':'allocate_components','version':o['version'],'components':{'software':1},'confirmed':True},headers)[0],(403,404))
        self.assertEqual(self.action(i,'allocate_components',True,components={'software':1,'network':2,'membership':3},confirmed=True)[0],400)
        self.pay(i);self.assertEqual(self.action(i,'allocate_components',True,components={'software':3000,'network':2000,'membership':5000},confirmed=True)[0],409)
    def test_production_cannot_pay_unsplit_and_changed_quote_invalidates_split(self):
        i=self.new();self.assertEqual(self.action(i,'quote',True,amount_cents=10000,plan='new terms',payment_info='fixture')[0],200)
        self.assertEqual(self.order(i)['components'],[])
        with patch.dict(os.environ,{'CHENGLU_PRODUCTION':'1'}):self.assertEqual(self.action(i,'accept_quote')[0],409)
    def test_member_partial_then_full_wallet_never_double_credits(self):
        i=self.new();self.pay(i,True);l=self.license(i);d=self.device(l);self.assertIsNone(l['expires'])
        self.assertEqual(self.action(i,'component_refund',kind='membership',reason='fixture refund')[0],200)
        self.config(d) # Permanent software is not disabled by membership refund.
        refund=self.order(i)['component_refunds'][0]
        self.assertEqual(self.action(i,'request_refund',reason='racing full refund')[0],409)
        self.assertEqual(self.action(i,'complete_component_refund',True,refund_id=refund['id'],amount_cents=5001,reference='fixture',confirmed=True)[0],400)
        self.assertEqual(self.action(i,'complete_component_refund',True,refund_id=refund['id'],amount_cents=4000,reference='fixture',confirmed=True)[0],200)
        self.assertEqual(self.action(i,'complete_component_refund',True,refund_id=refund['id'],amount_cents=4000,reference='duplicate',confirmed=True)[0],409)
        self.assertEqual(self.action(i,'request_refund',reason='rest')[0],200)
        self.assertEqual(self.action(i,'refund',True,refund_reference='fixture')[0],200)
        with app.connect() as c:
            total=c.execute("SELECT SUM(delta) FROM wallet_ledger WHERE (kind='component_refund' AND reference=?) OR (kind='order_refund' AND reference=?)",(refund['id'],i)).fetchone()[0];self.assertEqual(total,10000)
    def test_network_refund_queues_manual_work_and_old_credential_never_returns(self):
        i=self.new();self.pay(i);l=self.license(i);d=self.device(l);code,r=self.exits(l,ip='9.9.9.9');self.assertEqual(code,200,r);l=r['license']
        self.assertEqual(len(self.config(d)['exits']),1)
        self.assertEqual(self.action(i,'component_refund',kind='network',reason='stop network')[0],200);self.assertEqual(self.config(d)['exits'],[])
        refund=self.order(i)['component_refunds'][0]
        complete=dict(refund_id=refund['id'],amount_cents=2000,reference='network-refund-'+i,confirmed=True)
        self.assertEqual(self.action(i,'complete_component_refund',True,**complete)[0],409)
        task=next(t for t in self.admin.call('/api/admin/upstream-tasks')[1]['tasks'] if t['dedupe'].startswith(refund['id']))
        self.assertNotIn('password',json.dumps(task))
        self.assertEqual(self.customer.call('/api/admin/upstream-tasks')[0],403)
        self.assertEqual(self.admin.call('/api/admin/upstream-tasks/update',dict(id=task['id'],version=1,state='completed',note='skip',receipt='r',confirmed=True))[0],409)
        for version,state in [(1,'working'),(2,'retry'),(3,'working'),(4,'completed')]:
            code,r=self.admin.call('/api/admin/upstream-tasks/update',dict(id=task['id'],version=version,state=state,note='fixture validation',receipt='supplier-fixture-'+i,confirmed=True));self.assertEqual(code,200,r)
        self.assertEqual(self.action(i,'complete_component_refund',True,**complete)[0],200);self.assertEqual(self.config(d)['exits'],[])
        next_order=self.new();self.pay(next_order);next_license=self.license(next_order)
        code,value=self.exits(next_license,ip='9.9.9.9');self.assertEqual(code,200,value) # Receipt retires old assignment; new credentials may reuse the IP.
    def test_software_survives_network_expiry_and_reconcile_is_idempotent(self):
        i=self.new();self.pay(i);l=self.license(i);d=self.device(l);self.assertEqual(self.exits(l,ip='1.1.1.1')[0],200)
        with app.connect() as c:
            c.execute("UPDATE order_components SET expires=? WHERE order_id=? AND kind='network'",(int(time.time())-1,i))
            self.assertGreaterEqual(app.service_lifecycle.reconcile_expired(c,app.DATA),1)
            self.assertEqual(app.service_lifecycle.reconcile_expired(c,app.DATA),0)
        self.assertEqual(self.config(d)['exits'],[])
    def test_recovery_revokes_old_device_and_requires_supplier_rotation(self):
        i=self.new();self.pay(i);l=self.license(i);old=self.device(l)
        code,r=self.exits(l,ip='208.67.222.222',secret='unique-recovery');self.assertEqual(code,200,r);l=r['license']
        code,r=self.update(l,'recover');self.assertEqual(code,200,r);l=r['license']
        self.assertEqual(base.Client(self.base).call('/api/client/device/config',headers={'Authorization':'Bearer '+old['deviceToken']})[0],401)
        new=self.device(l);self.assertEqual(self.config(new)['exits'],[])
        self.assertEqual(self.exits(l,ip='208.67.222.222',secret='unique-recovery')[0],409)
    def test_split_renewal_extends_network_not_software_expiry(self):
        i=self.new();self.pay(i);l=self.license(i)
        with app.connect() as c:c.execute("UPDATE orders SET status='delivered' WHERE id=?",(i,))
        renewal=self.new('renew-pro-month',i);self.pay(renewal)
        code,r=self.update(l,'renew',order_id=renewal);self.assertEqual(code,200,r);self.assertIsNone(r['license']['expires'])
        with app.connect() as c:
            original=c.execute("SELECT expires FROM order_components WHERE order_id=? AND kind='network'",(i,)).fetchone()[0]
            end=c.execute("SELECT expires FROM order_components WHERE order_id=? AND kind='network'",(renewal,)).fetchone()[0]
            self.assertEqual(end-original,30*86400)
        self.assertEqual(self.action(i,'component_refund',kind='membership',reason='premature')[0],409)
        self.assertEqual(self.action(renewal,'component_refund',kind='network',reason='unused extension')[0],200)
        with app.connect() as c:self.assertEqual(app.service_lifecycle.network_end(c,i),original)
    def test_unstarted_refund_can_be_rejected_but_started_task_cannot_restore_credentials(self):
        i=self.new();self.pay(i);l=self.license(i);d=self.device(l)
        self.assertEqual(self.exits(l,ip='4.2.2.2')[0],200)
        self.assertEqual(self.action(i,'component_refund',kind='network',reason='first')[0],200)
        refund=self.order(i)['component_refunds'][-1]
        self.assertEqual(self.action(i,'reject_component_refund',True,refund_id=refund['id'],note='not performed',confirmed=True)[0],200)
        self.assertEqual(len(self.config(d)['exits']),1)
        self.assertEqual(self.action(i,'component_refund',kind='network',reason='second')[0],200)
        refund=next(r for r in self.order(i)['component_refunds'] if r['state']=='requested')
        task=next(t for t in self.admin.call('/api/admin/upstream-tasks')[1]['tasks'] if t['dedupe'].startswith(refund['id']))
        self.assertEqual(self.admin.call('/api/admin/upstream-tasks/update',dict(id=task['id'],version=1,state='working',note='started'))[0],200)
        self.assertEqual(self.action(i,'reject_component_refund',True,refund_id=refund['id'],note='unsafe restore',confirmed=True)[0],409)
        self.assertEqual(self.config(d)['exits'],[])
    def test_renewal_link_normalizes_to_original_and_refund_task_stays_on_refunded_order(self):
        i=self.new();self.pay(i);l=self.license(i);self.assertEqual(self.exits(l,ip='4.2.2.1')[0],200)
        with app.connect() as c:c.execute("UPDATE orders SET status='delivered' WHERE id=?",(i,))
        renewal=self.new('renew-pro-month',i);self.pay(renewal)
        with app.connect() as c:c.execute("UPDATE orders SET status='delivered' WHERE id=?",(renewal,))
        again=self.new('renew-pro-month',renewal);self.assertEqual(self.order(again)['renewal_of'],i)
        self.assertEqual(self.action(i,'request_refund',reason='skip paid renewal')[0],409)
        self.assertEqual(self.action(renewal,'component_refund',kind='network',reason='unused renewal')[0],200)
        refund=self.order(renewal)['component_refunds'][0]
        task=next(t for t in self.admin.call('/api/admin/upstream-tasks')[1]['tasks'] if t['dedupe'].startswith(refund['id']))
        self.assertEqual(task['order_id'],renewal);self.assertEqual(task['license_id'],l['id'])
        self.assertEqual(self.action(renewal,'complete_component_refund',True,refund_id=refund['id'],amount_cents=4000,reference='unperformed',confirmed=True)[0],409)
    def test_line_feedback_is_owner_scoped_idempotent_and_replyable(self):
        i=self.new();self.pay(i);l=self.license(i);d=self.device(l);payload={'requestId':str(uuid.uuid4()),'sampleCount':3,'switched':False};headers={'Authorization':'Bearer '+d['deviceToken']}
        client=base.Client(self.base);code,r=client.call('/api/client/device/line-feedback',payload,headers);self.assertEqual(code,200,r);ticket=r['data']['ticketId'];self.assertEqual(client.call('/api/client/device/line-feedback',payload,headers)[1]['data']['ticketId'],ticket)
        self.assertEqual(self.admin.call('/api/tickets/'+ticket+'/reply',{'body':'fixture response'})[0],200)
        self.assertEqual(self.other.call('/api/tickets/'+ticket+'/reply',{'body':'unauthorized'})[0],404)
        payload['requestId']=str(uuid.uuid4());payload['exitId']=str(uuid.uuid4());self.assertEqual(client.call('/api/client/device/line-feedback',payload,headers)[0],403)
    def test_membership_refund_blocks_existing_credential_grant(self):
        i=self.new();self.pay(i);self.license(i)
        with app.connect() as c:
            batch='b_'+uuid.uuid4().hex;account='a_'+uuid.uuid4().hex
            c.execute('INSERT INTO mailbox_batches VALUES(?,?,?,?)',(batch,'example.test','claude',int(time.time())))
            c.execute('INSERT INTO account_inventory(id,batch_id,email,product_id,status,expires_at,order_id,created_at) VALUES(?,?,?,?,?,?,?,?)',(account,batch,account+'@example.test','claude','assigned',int(time.time())+86400,i,int(time.time())))
            user=c.execute("SELECT * FROM users WHERE email='customer@example.test'").fetchone();app.pickup.entitled(c,user,account)
        self.assertEqual(self.action(i,'component_refund',kind='membership',reason='stop')[0],200)
        with app.connect() as c:
            with self.assertRaises(app.operations.OpsError):app.pickup.entitled(c,user,account)
        refund=self.order(i)['component_refunds'][0]
        self.assertEqual(self.action(i,'complete_component_refund',True,refund_id=refund['id'],amount_cents=5000,reference='fixture',confirmed=True)[0],409)

if __name__=='__main__':unittest.main()
