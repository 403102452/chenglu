import unittest,json
import test_workflow as base
app=base.app
class StorefrontCheckout(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    def payload(self,sku='bundle-pro',**kw):return dict(sku=sku,quantity=1,notes='独立测试订单',request_key=app.uid('web_'),**kw)
    def order(self,ident):return next(o for o in self.customer.call('/api/orders')[1]['orders'] if o['id']==ident)
    def test_server_owned_price_and_snapshot(self):
        p=self.payload();p['amount_cents']=1
        code,r=self.customer.call('/api/checkout',p);self.assertEqual(code,200,r)
        o=self.order(r['id']);self.assertEqual(o['amount_cents'],119600);self.assertEqual(o['status'],'pending_review');self.assertEqual(o['products'][0]['sku'],'bundle-pro')
        self.assertEqual(self.customer.call('/api/checkout',p)[1]['id'],r['id'])
        p['sku']='bundle-max';self.assertEqual(self.customer.call('/api/checkout',p)[0],409)
    def test_access_and_csrf(self):
        p=self.payload('gpt-plus');self.assertEqual(base.Client(self.base).call('/api/checkout',p)[0],401)
        self.assertEqual(self.customer.call('/api/checkout',p,{'X-CSRF-Token':'wrong'})[0],403)
        code,r=self.customer.call('/api/checkout',p);self.assertEqual(code,200)
        self.assertNotIn(r['id'],[o['id'] for o in self.other.call('/api/orders')[1]['orders']])
    def test_disabled_pending_unknown_and_invalid_quantity(self):
        for sku in ['kyc-service','upgrade-pro','claude-max20','antigravity-pending','muse-pending','bad']:
            self.assertIn(self.customer.call('/api/checkout',self.payload(sku))[0],[404,409])
        for n in [0,-1,1.5,True,10001]:
            p=self.payload();p['quantity']=n;self.assertEqual(self.customer.call('/api/checkout',p)[0],400)
        p=self.payload();p['quantity']=2;self.assertEqual(self.customer.call('/api/checkout',p)[0],400)
    def test_difference_and_all_visible_prices(self):
        p=self.payload('difference-unit');p['quantity']=357
        code,r=self.customer.call('/api/checkout',p);self.assertEqual(code,200,r);self.assertEqual(self.order(r['id'])['amount_cents'],35700)
        for sku,expected in [('software-lifetime',32700),('bundle-max',271800),('claude-pro',39200),('claude-max5',168500),('gpt-plus',17000),('gpt-pro5',84800),('gpt-pro20',179400),('gpt-pro50',413100)]:
            code,r=self.customer.call('/api/checkout',self.payload(sku));self.assertEqual(code,200,r);self.assertEqual(self.order(r['id'])['amount_cents'],expected)
    def test_renewal_requires_owned_delivered_bundle(self):
        self.assertEqual(self.customer.call('/api/checkout',self.payload('renew-pro-month',renewal_of='missing'))[0],409)
        code,r=self.customer.call('/api/checkout',self.payload());ident=r['id']
        self.assertEqual(self.customer.call('/api/checkout',self.payload('renew-pro-month',renewal_of=ident))[0],409)
        with app.connect() as c:c.execute("UPDATE orders SET status='delivered' WHERE id=?",(ident,))
        self.assertEqual(self.other.call('/api/checkout',self.payload('renew-pro-month',renewal_of=ident))[0],409)
        code,r=self.customer.call('/api/checkout',self.payload('renew-pro-quarter',renewal_of=ident));self.assertEqual(code,200,r);self.assertEqual(self.order(r['id'])['amount_cents'],130500)
if __name__=='__main__':unittest.main(verbosity=2)
