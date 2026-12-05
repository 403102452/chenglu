import copy,json,unittest,uuid
import test_workflow as base
app=base.app
class StorefrontAdmin(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    def setUp(self):
        with app.connect() as c:
            c.execute("DELETE FROM settings WHERE key LIKE 'storefront.%'");c.execute('DELETE FROM rate_limits');c.execute('UPDATE products SET active=1')
    def public(self):return base.Client(self.base).call('/api/storefront')[1]
    def group_payload(self,ident='bundle'):
        catalog=self.admin.call('/api/admin/storefront')[1]['catalog'];g=next(g for g in catalog['items'] if g['id']==ident)
        return {'id':g['id'],'name':g['name'],'description':g['description'],'visible':True,'revision':catalog['revision'],'variants':[{k:v[k] for k in ('id','label','price_cents','available')} for v in g['variants']]}
    def test_price_description_publish_checkout_and_old_order_snapshot(self):
        public=self.public();p={'sku':'bundle-pro','quantity':1,'request_key':str(uuid.uuid4()),'catalog_revision':public['catalog']['revision']}
        code,old=self.customer.call('/api/checkout',p);self.assertEqual(code,200,old)
        group=self.group_payload();group.update(name='后台新名称',description='后台新介绍');group['variants'][0]['price_cents']=123456
        code,r=self.admin.call('/api/admin/storefront/catalog',group);self.assertEqual(code,200,r)
        new=self.public()['catalog'];g=next(g for g in new['items'] if g['id']=='bundle');self.assertEqual(g['name'],'后台新名称');self.assertEqual(g['variants'][0]['price_cents'],123456)
        self.assertEqual(base.Client(self.base).call('/catalog.json')[1],new)
        p['request_key']=str(uuid.uuid4());self.assertEqual(self.customer.call('/api/checkout',p)[0],409)
        p['catalog_revision']=new['revision'];code,result=self.customer.call('/api/checkout',p);self.assertEqual(code,200,result)
        orders=self.customer.call('/api/orders')[1]['orders'];before=next(x for x in orders if x['id']==old['id']);after=next(x for x in orders if x['id']==result['id'])
        self.assertEqual(before['amount_cents'],119600);self.assertEqual(after['amount_cents'],123456);self.assertIn('后台新名称',after['products'][0]['name'])
        with app.connect() as c:self.assertEqual(app.storefront_admin.catalog(c,True),new)
    def test_hidden_or_disabled_cannot_checkout(self):
        p=self.group_payload();p['visible']=False;self.assertEqual(self.admin.call('/api/admin/storefront/catalog',p)[0],200)
        self.assertNotIn('bundle',[g['id'] for g in self.public()['catalog']['items']]);self.assertEqual(self.customer.call('/api/checkout',{'sku':'bundle-pro','request_key':str(uuid.uuid4())})[0],404)
        p=self.group_payload();p['variants'][0]['available']=False;self.assertEqual(self.admin.call('/api/admin/storefront/catalog',p)[0],200)
        self.assertEqual(self.customer.call('/api/checkout',{'sku':'bundle-pro','request_key':str(uuid.uuid4())})[0],409)
    def test_admin_auth_csrf_conflicts_and_amount_validation(self):
        p=self.group_payload()
        self.assertEqual(self.customer.call('/api/admin/storefront')[0],403)
        self.assertEqual(base.Client(self.base).call('/api/admin/storefront')[0],401)
        self.assertEqual(self.admin.call('/api/admin/storefront/catalog',p,{'X-CSRF-Token':'bad'})[0],403)
        for amount in (0,-1,True,1.1,'100',100000001):
            value=copy.deepcopy(p);value['variants'][0]['price_cents']=amount;self.assertEqual(self.admin.call('/api/admin/storefront/catalog',value)[0],400)
        self.assertEqual(self.admin.call('/api/admin/storefront/catalog',p)[0],200)
        self.assertEqual(self.admin.call('/api/admin/storefront/catalog',p)[0],409)
    def test_content_notice_faq_and_settings_share_one_public_response(self):
        d=self.admin.call('/api/admin/storefront')[1]['content'];v=d['value'];v.update(heroTitle='新的首页标题',noticeEnabled=True,noticeTitle='测试公告',noticeBody='维护说明',faqs=[{'question':'问题','answer':'答案'}])
        self.assertEqual(self.admin.call('/api/admin/storefront/content',{'revision':d['revision'],'content':v})[0],200)
        self.assertEqual(self.public()['content']['heroTitle'],'新的首页标题');self.assertEqual(self.public()['content']['faqs'],v['faqs'])
        self.assertEqual(self.admin.call('/api/admin/settings',{'contactLabel':'我的客服','contactUrl':'https://example.test/support','clientVersion':'1.2.3'})[0],200)
        self.assertEqual(self.public()['settings']['clientVersion'],'1.2.3')
        self.assertEqual(self.admin.call('/api/admin/settings',{'macDownloadUrl':'https://example.test/mac'})[0],200)
        self.assertEqual(self.public()['settings']['contactLabel'],'我的客服') # Partial save does not erase other fields.
        self.assertEqual(self.admin.call('/api/admin/settings',{'contactUrl':'https://user:pass@example.test'})[0],400)
        self.assertNotIn('paymentInstructions',self.public()['settings'])
    def test_reference_stock_is_not_advertised_as_live_inventory(self):
        for g in self.public()['catalog']['items']:
            self.assertNotIn('reference_delivery',g)
            for v in g['variants']:self.assertNotIn('reference_stock',v)
    def test_order_and_ticket_updates_change_own_revision_not_another_customer(self):
        admin_before=self.admin.call('/api/sync')[1]['revision'];own=self.customer.call('/api/sync')[1]['revision'];other=self.other.call('/api/sync')[1]['revision']
        code,o=self.customer.call('/api/checkout',{'sku':'software-lifetime','request_key':str(uuid.uuid4())});self.assertEqual(code,200)
        self.assertNotEqual(self.admin.call('/api/sync')[1]['revision'],admin_before);self.assertNotEqual(self.customer.call('/api/sync')[1]['revision'],own);self.assertEqual(self.other.call('/api/sync')[1]['revision'],other)
        p={'subject':'前台咨询','body':'实际测试留言','order_id':o['id'],'request_key':str(uuid.uuid4())};code,t=self.customer.call('/api/tickets',p);self.assertEqual(code,200,t)
        self.assertEqual(self.customer.call('/api/tickets',p)[1]['id'],t['id']);p['body']='changed';self.assertEqual(self.customer.call('/api/tickets',p)[0],409)
        self.assertEqual(self.other.call('/api/tickets',p)[0],404)
        own=self.customer.call('/api/sync')[1]['revision'];self.assertEqual(self.admin.call('/api/tickets/'+t['id']+'/reply',{'body':'后台答复'})[0],200)
        self.assertNotEqual(self.customer.call('/api/sync')[1]['revision'],own);self.assertEqual(self.other.call('/api/sync')[1]['revision'],other)
if __name__=='__main__':unittest.main()
