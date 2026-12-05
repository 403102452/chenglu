"""Disposable inventory, device HTTP and accounting fixtures; no real vendors."""
import json,time,uuid,unittest,concurrent.futures
from unittest.mock import patch
import test_client_native_login as native
import test_workflow as workflow
import test_operations as ops_tests
import account_replacement,client_login

app=native.app
PATH='/api/admin/ops/account/replace'

class Replacement(unittest.TestCase):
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
    prepare_login=workflow.Workflow.prepare_login

    def fixture(self):
        device,old,license,order=self.seed()
        with app.connect() as c:
            row=dict(c.execute('SELECT * FROM account_inventory WHERE id=?',(old,)).fetchone())
            new='A'+uuid.uuid4().hex
            c.execute("INSERT INTO account_inventory(id,batch_id,email,product_id,status,expires_at,created_at) VALUES(?,?,?,'claude','ready',?,?)",(new,row['batch_id'],new+'@example.test',row['expires_at']+86400,int(time.time())))
        self.prepare_login({'id':new})
        return device,old,new,license,order,dict(old_account_id=old,new_account_id=new,old_version=1,new_version=1,request_key=str(uuid.uuid4()),upstream_revoked=True,evidence='synthetic supplier recovery receipt')

    def row(self,ident):
        with app.connect() as c:return dict(c.execute('SELECT * FROM account_inventory WHERE id=?',(ident,)).fetchone())

    def test_atomic_replacement_history_device_access_and_idempotency(self):
        d,old,new,l,order,body=self.fixture();wait=self.start(d,old)
        expiry=self.row(old)['expires_at']
        with app.connect() as c:before=c.execute('SELECT COUNT(*) FROM client_licenses').fetchone()[0]
        code,result=self.admin.call(PATH,body);self.assertEqual(code,200,result)
        self.assertEqual(self.row(old)['status'],'revoked');self.assertEqual(self.row(new)['status'],'assigned')
        self.assertEqual(self.row(new)['expires_at'],expiry);self.assertEqual(self.row(new)['order_id'],order)
        rows=self.call_device(d,'ai-accounts')[1]['data']['accounts'];self.assertEqual({a['id']:a['state'] for a in rows},{old:'revoked',new:'assigned'})
        with patch.object(client_login,'read_login_mail',side_effect=AssertionError('old account must not read mail')):self.assertEqual(self.poll(d,wait['requestId'])[0],403)
        with app.connect() as c:
            self.assertEqual(c.execute('SELECT state FROM client_login_waits WHERE id=?',(wait['requestId'],)).fetchone()[0],'cancelled')
            self.assertEqual(c.execute('SELECT COUNT(*) FROM client_licenses').fetchone()[0],before)
            count=c.execute('SELECT COUNT(*) FROM inventory_events WHERE account_id IN (?,?)',(old,new)).fetchone()[0]
        self.start(d,new)
        self.assertEqual(self.customer.call('/api/ops/accounts/login',{'id':old})[0],403)
        self.assertEqual(self.customer.call('/api/ops/accounts/login',{'id':new})[0],200)
        self.assertEqual(self.other.call('/api/ops/accounts/login',{'id':new})[0],404)
        self.assertNotIn(new,{a['id'] for a in self.other.call('/api/ops/accounts')[1]['accounts']})
        self.assertEqual(self.admin.call(PATH,body),(200,result))
        self.assertEqual(self.admin.call(PATH,dict(body,evidence='changed'))[0],409)
        with app.connect() as c:self.assertEqual(c.execute('SELECT COUNT(*) FROM inventory_events WHERE account_id IN (?,?)',(old,new)).fetchone()[0],count)
        self.assertNotIn('TEST-DELIVERY-SESSION',json.dumps(result))

    def test_roles_csrf_confirmation_and_input_validation(self):
        _,old,new,_,_,body=self.fixture()
        self.assertEqual(self.customer.call(PATH,body)[0],403)
        self.assertEqual(self.admin.call(PATH,body,{'X-CSRF-Token':'bad'})[0],403)
        for change in ({'upstream_revoked':False},{'upstream_revoked':'true'},{'old_version':True},{'new_version':0},{'request_key':'bad'},{'new_account_id':old},{'evidence':''}):
            self.assertEqual(self.admin.call(PATH,dict(body,**change))[0],400,change)
        self.assertEqual(self.row(old)['status'],'assigned');self.assertEqual(self.row(new)['status'],'ready')

    def test_inventory_conflicts_do_not_partially_revoke(self):
        for field,value in [('version',2),('expires_at',int(time.time())+1),('product_id','gpt'),('status','disabled'),('order_id','same')]:
            _,old,new,_,order,body=self.fixture()
            with app.connect() as c:c.execute('UPDATE account_inventory SET '+field+'=? WHERE id=?',(order if value=='same' else value,new))
            self.assertEqual(self.admin.call(PATH,body)[0],409,field)
            self.assertEqual(self.row(old)['status'],'assigned')
            with app.connect() as c:self.assertIsNone(c.execute('SELECT 1 FROM account_replacements WHERE old_account_id=?',(old,)).fetchone())

    def test_refund_customer_ban_and_expiry_gate(self):
        for mode in ('order_refund','component_refund','banned','expired','missing_credentials'):
            _,old,new,_,order,body=self.fixture()
            with app.connect() as c:
                if mode=='order_refund':c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(order,))
                if mode=='component_refund':c.execute("INSERT OR REPLACE INTO order_components(order_id,kind,amount_cents,state) VALUES(?,'membership',1,'refund_requested')",(order,))
                if mode=='banned':c.execute('INSERT OR REPLACE INTO client_customer_status SELECT user_id,1 FROM orders WHERE id=?',(order,))
                if mode=='expired':c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(int(time.time())-1,old))
                if mode=='missing_credentials':c.execute('DELETE FROM account_credentials WHERE account_id=?',(new,))
            code,_=self.admin.call(PATH,body);self.assertIn(code,(403,409),mode)
            self.assertEqual(self.row(new)['status'],'ready');self.assertEqual(self.row(old)['status'],'assigned')
            with app.connect() as c:c.execute('DELETE FROM client_customer_status')

    def test_failed_audit_rolls_back_all_mutations(self):
        _,old,new,_,_,body=self.fixture()
        class Failing:
            def event(self,*args):pass
            def event_audit(self,*args):raise RuntimeError('synthetic disk transaction failure')
        with self.assertRaises(RuntimeError):
            with app.connect() as c:
                c.execute('BEGIN IMMEDIATE');user=c.execute("SELECT * FROM users WHERE role='admin'").fetchone()
                account_replacement.replace(c,user,body,app.DATA,Failing())
        self.assertEqual(self.row(old)['status'],'assigned');self.assertEqual(self.row(new)['status'],'ready')
        with app.connect() as c:self.assertIsNone(c.execute('SELECT 1 FROM account_replacements WHERE old_account_id=?',(old,)).fetchone())

    def test_concurrent_requests_allocate_once(self):
        _,old,new,_,_,body=self.fixture();other=dict(body,request_key=str(uuid.uuid4()))
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            codes=list(pool.map(lambda b:self.admin.call(PATH,b)[0],(body,other)))
        self.assertEqual(sorted(codes),[200,409])
        with app.connect() as c:self.assertEqual(c.execute('SELECT COUNT(*) FROM account_replacements WHERE old_account_id=?',(old,)).fetchone()[0],1)

    def test_existing_revoke_timestamp_is_preserved(self):
        d,old,new,_,_,body=self.fixture();stamp=int(time.time())-31*86400
        with app.connect() as c:
            c.execute("UPDATE account_inventory SET status='revoked' WHERE id=?",(old,))
            c.execute("INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,'revoke','fixture',?)",(old,stamp))
        self.assertEqual(self.admin.call(PATH,body)[0],200)
        self.assertEqual([a['id'] for a in self.call_device(d,'ai-accounts')[1]['data']['accounts']],[new])
        with app.connect() as c:self.assertEqual(c.execute("SELECT MAX(created_at) FROM inventory_events WHERE account_id=? AND action='revoke'",(old,)).fetchone()[0],stamp)

    def test_replacement_during_mail_read_discards_old_magic_link(self):
        d,old,_,_,_,body=self.fixture();wait=self.start(d,old)
        def read(*args):
            code,result=self.admin.call(PATH,body);self.assertEqual(code,200,result)
            return {'url':'https://claude.ai/magic-link#never-deliver-old-account','messageDigest':'a'*64}
        with patch.object(client_login,'read_login_mail',side_effect=read):
            code,result=self.poll(d,wait['requestId']);self.assertEqual(code,403);self.assertNotIn('never-deliver',json.dumps(result))
        with app.connect() as c:self.assertIsNone(c.execute("SELECT 1 FROM client_login_consumed WHERE digest=?",('a'*64,)).fetchone())

    def test_new_inventory_cannot_serve_two_orders(self):
        _,old,new,_,_,body=self.fixture();_,other,_,_,_,second=self.fixture()
        second.update(new_account_id=new,new_version=1)
        self.assertEqual(self.admin.call(PATH,body)[0],200)
        self.assertEqual(self.admin.call(PATH,second)[0],409)
        self.assertEqual(self.row(other)['status'],'assigned')


class RenewalReplacement(unittest.TestCase):
    setUpClass=classmethod(workflow.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(workflow.Workflow.tearDownClass.__func__)
    create=workflow.Workflow.create
    quoted=workflow.Workflow.quoted
    order=workflow.Workflow.order
    action=workflow.Workflow.action
    prepare_login=workflow.Workflow.prepare_login
    fund=ops_tests.ExtendedWorkflow.fund
    wallet_balance=ops_tests.ExtendedWorkflow.wallet_balance
    batch=ops_tests.ExtendedWorkflow.batch
    inventory_action=ops_tests.ExtendedWorkflow.inventory_action
    renewal_fixture=ops_tests.ExtendedWorkflow.renewal_fixture
    renewal_order=ops_tests.ExtendedWorkflow.renewal_order

    def ready(self,key):
        _,rows=self.batch(key);new=self.inventory_action(rows[0],'mailbox_ready',provider_reference='TEST-REPLACEMENT')
        new=self.inventory_action(new,'platform_ready',expires_on='2099-01-01');self.prepare_login(new);return new

    def swap(self,old,new):
        body=dict(old_account_id=old['id'],new_account_id=new['id'],old_version=old['version'],new_version=new['version'],request_key=str(uuid.uuid4()),upstream_revoked=True,evidence='synthetic replacement evidence')
        code,result=self.admin.call(PATH,body);self.assertEqual(code,200,result)
        return next(a for a in self.admin.call('/api/admin/ops')[1]['accounts'] if a['id']==new['id'])

    def test_renewal_migration_reverse_and_full_wallet_refund_once(self):
        old,order=self.renewal_fixture('replacement-refund');original=old['expires_at'];renewal=self.renewal_order(order)
        old=self.inventory_action(old,'renew',order_id=renewal['id'],expires_on='2091-01-01')
        renewal=self.action(self.admin,renewal,'deliver',delivery='fixture renewal delivered')
        balance=self.wallet_balance();new=self.swap(old,self.ready('replacement-ready'))
        self.assertEqual(new['expires_at'],old['expires_at']);self.assertEqual(len(new['renewals']),1)
        self.assertEqual(new['renewals'][0]['order_id'],renewal['id']);self.assertEqual(self.wallet_balance(),balance)
        with app.connect() as c:
            self.assertEqual(c.execute('SELECT COUNT(*) FROM account_renewals WHERE order_id=?',(renewal['id'],)).fetchone()[0],1)
            self.assertTrue(app.operations.delivery_readiness(c,c.execute('SELECT * FROM orders WHERE id=?',(order['id'],)).fetchone())['ready'])
        renewal=self.action(self.customer,renewal,'request_refund',reason='synthetic renewal refund')
        new=self.inventory_action(new,'reverse_renewal',order_id=renewal['id']);self.assertEqual(new['expires_at'],original)
        renewal=self.action(self.admin,renewal,'refund');self.assertEqual(self.wallet_balance(),balance+1000)
        order=self.action(self.customer,order,'request_refund',reason='synthetic original refund')
        new=self.inventory_action(new,'revoke');order=self.action(self.admin,order,'refund')
        self.assertEqual(self.wallet_balance(),balance+1000+19900)
        self.assertEqual(self.admin.call('/api/admin/orders/'+order['id']+'/action',{'action':'refund','version':order['version']})[0],409)
        self.assertEqual(self.wallet_balance(),balance+20900)

    def test_replacement_chain_preserves_renewal_identity(self):
        old,order=self.renewal_fixture('replacement-chain');r=self.renewal_order(order)
        old=self.inventory_action(old,'renew',order_id=r['id'],expires_on='2091-01-01')
        second=self.swap(old,self.ready('replacement-second'));third=self.swap(second,self.ready('replacement-third'))
        self.assertEqual(third['expires_at'],old['expires_at']);self.assertEqual(len(third['renewals']),1)
        with app.connect() as c:
            self.assertEqual(c.execute("SELECT COUNT(*) FROM account_inventory WHERE order_id=? AND status='assigned'",(order['id'],)).fetchone()[0],1)
            self.assertEqual(c.execute('SELECT COUNT(*) FROM account_replacements WHERE order_id=?',(order['id'],)).fetchone()[0],2)

    def test_refunding_active_renewal_blocks_replacement(self):
        old,order=self.renewal_fixture('replacement-pending-refund');r=self.renewal_order(order)
        old=self.inventory_action(old,'renew',order_id=r['id'],expires_on='2091-01-01');new=self.ready('replacement-refund-block')
        self.action(self.customer,r,'request_refund',reason='synthetic pending refund')
        body=dict(old_account_id=old['id'],new_account_id=new['id'],old_version=old['version'],new_version=new['version'],request_key=str(uuid.uuid4()),upstream_revoked=True,evidence='synthetic receipt')
        self.assertEqual(self.admin.call(PATH,body)[0],409)
        with app.connect() as c:
            self.assertEqual(c.execute('SELECT status FROM account_inventory WHERE id=?',(new['id'],)).fetchone()[0],'ready')
            self.assertEqual(c.execute('SELECT account_id FROM account_renewals WHERE order_id=?',(r['id'],)).fetchone()[0],old['id'])

if __name__=='__main__':unittest.main()
