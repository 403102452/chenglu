import importlib.util, json, tempfile, threading, unittest, urllib.request, urllib.error, http.cookiejar, sys, os
from pathlib import Path
spec=importlib.util.spec_from_file_location('chenglu',Path(__file__).resolve().parents[1]/'server.py')
app=importlib.util.module_from_spec(spec);spec.loader.exec_module(app)

class Client:
    def __init__(self,base):
        self.base=base;self.csrf='';self.opener=urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    def call(self,path,data=None,headers=None):
        h={'Content-Type':'application/json','X-CSRF-Token':self.csrf};h.update(headers or {})
        req=urllib.request.Request(self.base+path,data=None if data is None else json.dumps(data).encode(),headers=h)
        try:
            with self.opener.open(req,timeout=10) as response:code=response.status;raw=response.read()
        except urllib.error.HTTPError as e:code=e.code;raw=e.read()
        result=json.loads(raw)
        if 'csrf' in result:self.csrf=result['csrf'] or ''
        return code,result

class Workflow(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp=tempfile.TemporaryDirectory();app.DATA=Path(cls.temp.name);app.DB=app.DATA/'test.sqlite3';app.initialize()
        with app.connect() as c:c.execute('INSERT INTO users VALUES(?,?,?,?,?)',('test_admin','admin@example.test',app.password_hash('Test-admin-93751'),'admin',app.now()))
        cls.server=app.ThreadingHTTPServer(('127.0.0.1',0),app.Handler);port=cls.server.server_address[1];cls.base=f'http://127.0.0.1:{port}';cls.server.allowed_hosts={f'127.0.0.1:{port}'}
        cls.thread=threading.Thread(target=cls.server.serve_forever,daemon=True);cls.thread.start()
        cls.admin=Client(cls.base);assert cls.admin.call('/api/login',{'email':'admin@example.test','password':'Test-admin-93751'})[0]==200
        cls.customer=Client(cls.base);assert cls.customer.call('/api/register',{'email':'customer@example.test','password':'Test-customer-93751'})[0]==200
        cls.other=Client(cls.base);assert cls.other.call('/api/register',{'email':'other@example.test','password':'Test-other-93751'})[0]==200
    @classmethod
    def tearDownClass(cls):cls.server.shutdown();cls.server.server_close();cls.temp.cleanup()
    def create(self,products=None):
        code,r=self.customer.call('/api/orders',{'products':products or ['claude'],'notes':'开发用途','request_key':app.uid('request_')});self.assertEqual(code,200,r);return self.order(r['id'])
    def order(self,order_id):
        code,r=self.customer.call('/api/orders');self.assertEqual(code,200);return next(o for o in r['orders'] if o['id']==order_id)
    def action(self,client,o,action,**values):
        prefix='/api/admin/' if client is self.admin else '/api/'
        code,r=client.call(prefix+'orders/'+o['id']+'/action',{'action':action,'version':o['version'],**values});self.assertEqual(code,200,r);return r['order']
    def quoted(self):
        o=self.create();return self.action(self.admin,o,'quote',amount_cents=19900,plan='测试方案，30 天，核实到账后交付，按约定退款',payment_info='测试专用，不实际收款',valid_days=7)
    def paid(self):
        o=self.quoted();o=self.action(self.customer,o,'accept_quote');o=self.action(self.customer,o,'payment_report',payment_reference='TEST-REFERENCE');return self.action(self.admin,o,'mark_paid',note='测试环境核实')
    def prepare_login(self,a):
        code,r=self.admin.call('/api/admin/accounts/credentials',{'id':a['id'],'version':a.get('credentials',{}).get('version',0) if a.get('credentials') else 0,'session_key':'TEST-DELIVERY-SESSION','client_login':True,'confirmed':True,'password':'Test-admin-93751'})
        self.assertEqual(code,200,r)
    def prepare_order_account(self,o,product='claude',credentials=True):
        code,r=self.admin.call('/api/admin/ops/batches',{'domain':'qa.example.com','prefix':'delivery','product_id':product,'count':1,'request_key':app.uid('delivery_')});self.assertEqual(code,200,r)
        a=next(a for a in self.admin.call('/api/admin/ops')[1]['accounts'] if a['batch_id']==r['id'])
        for action,values in [('mailbox_ready',{'provider_reference':'TEST-DELIVERY'}),('platform_ready',{'expires_on':'2099-01-01'}),('assign',{'order_id':o['id']})]:
            code,r=self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':action,'evidence':'测试验收记录',**values});self.assertEqual(code,200,r)
            a=next(row for row in self.admin.call('/api/admin/ops')[1]['accounts'] if row['id']==a['id'])
        if credentials:self.prepare_login(a)
        return a
    def test_01_full_lifecycle_and_renewal(self):
        o=self.quoted();self.assertEqual(o['status'],'quoted');o=self.action(self.customer,o,'accept_quote');o=self.action(self.customer,o,'payment_report',payment_reference='TEST-PAID-1');o=self.action(self.admin,o,'mark_paid',note='test receipt');o=self.action(self.admin,o,'start_delivery');self.prepare_order_account(o);o=self.action(self.admin,o,'deliver',delivery='已开通；测试访问说明；有效期 30 天');self.assertEqual(o['status'],'delivered');self.assertIn('已开通',o['delivery']);o=self.action(self.customer,o,'confirm_receipt');self.assertEqual(o['status'],'completed');self.assertEqual(o['payment_source'],'external');self.assertEqual(len(o['events']),9);self.assertIn('account_assigned',[e['action'] for e in o['events']])
        code,r=self.customer.call('/api/orders',{'products':['claude'],'notes':'续费一月','renewal_of':o['id'],'request_key':app.uid('renew_')});self.assertEqual(code,200,r);renewal=self.order(r['id']);self.assertEqual(renewal['renewal_of'],o['id']);self.assertEqual(renewal['status'],'pending_review');self.assertEqual(self.order(o['id'])['status'],'completed')
    def test_02_permissions_csrf_and_hidden_data(self):
        o=self.create();code,r=self.other.call('/api/orders/'+o['id']+'/action',{'action':'cancel','version':1});self.assertEqual(code,404)
        code,r=self.other.call('/api/orders');self.assertNotIn(o['id'],[v['id'] for v in r['orders']]);self.assertEqual(self.customer.call('/api/admin/overview')[0],403)
        self.assertEqual(self.customer.call('/api/admin/orders/'+o['id']+'/action',{'action':'mark_paid','version':1})[0],403)
        self.assertEqual(self.customer.call('/api/orders',{'products':['claude'],'request_key':'csrf-test'},headers={'X-CSRF-Token':'wrong'})[0],403)
        self.assertEqual(self.customer.call('/api/orders',{'products':['claude'],'request_key':'origin-test'},headers={'Origin':'https://evil.example'})[0],403)
        self.assertEqual(Client(self.base).call('/api/orders')[0],401)
        code,r=self.customer.call('/api/me');self.assertNotIn('password',r['user'])
        code,r=self.customer.call('/api/products');self.assertNotIn('amount_cents',str(r))
    def test_03_idempotency_state_machine_and_concurrency(self):
        payload={'products':['gpt'],'notes':'test','request_key':'same-request-key'};code,a=self.customer.call('/api/orders',payload);code,b=self.customer.call('/api/orders',payload);self.assertEqual(a['id'],b['id'])
        o=self.order(a['id']);self.assertEqual(self.customer.call('/api/orders/'+o['id']+'/action',{'action':'confirm_receipt','version':o['version']})[0],409)
        self.assertEqual(self.admin.call('/api/admin/orders/'+o['id']+'/action',{'action':'deliver','version':o['version'],'delivery':'未经付款'})[0],409)
        o2=self.action(self.customer,o,'cancel');self.assertEqual(o2['status'],'cancelled');self.assertEqual(self.customer.call('/api/orders/'+o['id']+'/action',{'action':'cancel','version':o['version']})[0],409)
    def test_04_refund_reject_restore_and_complete(self):
        o=self.paid();o=self.action(self.admin,o,'start_delivery');o=self.action(self.customer,o,'request_refund',reason='测试退款');o=self.action(self.admin,o,'reject_refund',note='测试补充说明');self.assertEqual(o['status'],'delivering');o=self.action(self.customer,o,'request_refund',reason='重新确认退款');o=self.action(self.admin,o,'refund',refund_reference='TEST-REFUND-FINISHED');self.assertEqual(o['status'],'refunded');self.assertEqual(o['refund_reference'],'TEST-REFUND-FINISHED')
        self.assertEqual(self.admin.call('/api/admin/orders/'+o['id']+'/action',{'action':'refund','version':o['version'],'refund_reference':'duplicate'})[0],409)
    def test_05_payment_rejection_and_quote_expiry(self):
        o=self.quoted();o=self.action(self.customer,o,'accept_quote');o=self.action(self.customer,o,'payment_report',payment_reference='wrong');o=self.action(self.admin,o,'reject_payment',note='未查到到账记录');self.assertEqual(o['status'],'awaiting_payment');o=self.action(self.customer,o,'payment_report',payment_reference='correct');self.assertEqual(o['status'],'payment_review')
        expired=self.quoted()
        with app.connect() as c:c.execute('UPDATE orders SET quote_expires=? WHERE id=?',(app.now()-100,expired['id']))
        self.assertEqual(self.customer.call('/api/orders/'+expired['id']+'/action',{'action':'accept_quote','version':expired['version']})[0],400)
    def test_06_tickets_reply_close_and_reopen(self):
        o=self.create();code,r=self.customer.call('/api/tickets',{'subject':'测试售后','order_id':o['id'],'body':'测试问题'});self.assertEqual(code,200);ticket=r['id']
        self.assertEqual(self.other.call('/api/tickets/'+ticket+'/reply',{'body':'越权'})[0],404)
        self.assertEqual(self.admin.call('/api/tickets/'+ticket+'/reply',{'body':'已处理，请复查'})[0],200)
        code,r=self.customer.call('/api/tickets');t=next(t for t in r['tickets'] if t['id']==ticket);self.assertEqual(t['status'],'replied');self.assertEqual(len(t['messages']),2)
        self.assertEqual(self.customer.call('/api/tickets/'+ticket+'/close',{})[0],200)
        self.assertEqual(self.customer.call('/api/tickets/'+ticket+'/reply',{'body':'还有一个问题'})[0],200)
        code,r=self.customer.call('/api/tickets');self.assertEqual(next(t for t in r['tickets'] if t['id']==ticket)['status'],'open')
    def test_07_product_settings_validation_and_audit(self):
        code,r=self.admin.call('/api/admin/overview');p=next(p for p in r['products'] if p['id']=='muse');p['active']=False;self.assertEqual(self.admin.call('/api/admin/product',p)[0],200)
        code,r=self.customer.call('/api/products');self.assertNotIn('muse',[p['id'] for p in r['products']]);self.assertEqual(self.customer.call('/api/orders',{'products':['muse'],'request_key':'disabled'})[0],400)
        p['active']=True;self.assertEqual(self.admin.call('/api/admin/product',p)[0],200)
        self.assertEqual(self.admin.call('/api/admin/settings',{'contactUrl':'javascript:alert(1)'})[0],400)
        self.assertEqual(self.customer.call('/api/orders',{'products':['claude','claude'],'request_key':'duplicate-product'})[0],400)
        code,r=self.admin.call('/api/admin/overview');self.assertTrue(any(a['action']=='update_product' for a in r['audit']))
    def test_08_password_change_invalidates_old_sessions(self):
        a=Client(self.base);b=Client(self.base);creds={'email':'password@example.test','password':'initial-password-93751'};self.assertEqual(a.call('/api/register',creds)[0],200);self.assertEqual(b.call('/api/login',creds)[0],200)
        self.assertEqual(a.call('/api/password',{'old_password':creds['password'],'new_password':'new-password-93751'})[0],200);self.assertEqual(b.call('/api/orders')[0],401);self.assertEqual(a.call('/api/orders')[0],200)
        self.assertEqual(a.call('/api/logout',{})[0],200);self.assertEqual(a.call('/api/orders')[0],401)
    def test_09_private_files_and_security_headers(self):
        req=urllib.request.Request(self.base+'/')
        with urllib.request.urlopen(req) as r:self.assertEqual(r.status,200);self.assertEqual(r.headers['X-Frame-Options'],'DENY');self.assertIn("default-src 'self'",r.headers['Content-Security-Policy'])
        for path in ('/.data/chenglu.sqlite3','/server.py','/../server.py'):
            self.assertEqual(Client(self.base).call(path)[0],404)
    def test_10_durable_database_records(self):
        o=self.create()
        with app.connect() as c:row=c.execute('SELECT * FROM orders WHERE id=?',(o['id'],)).fetchone();self.assertEqual(row['status'],'pending_review');self.assertEqual(json.loads(row['products'])[0]['id'],'claude')

if __name__=='__main__':unittest.main(verbosity=2)
