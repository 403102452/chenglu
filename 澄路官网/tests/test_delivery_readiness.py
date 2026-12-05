import unittest
import test_registration_details as base
from test_workflow import app

class DeliveryReadiness(base.RegistrationDetails):
    def funded_order(self,key,products=None):
        self.fund('TEST-DELIVERY-'+key,100000)
        o=self.create(products)
        o=self.action(self.admin,o,'quote',amount_cents=1000,plan='测试完整账号交付',payment_info='测试余额',valid_days=7)
        o=self.action(self.customer,o,'accept_quote')
        return self.action(self.customer,o,'wallet_pay')
    def try_deliver(self,o):
        return self.admin.call('/api/admin/orders/'+o['id']+'/action',{'action':'deliver','version':o['version'],'delivery':'测试交付说明'})
    def test_61_first_purchase_requires_account_and_customer_credentials(self):
        o=self.funded_order('61');before=self.wallet_balance()
        self.assertEqual(self.try_deliver(o)[0],409)
        self.assertFalse(self.order(o['id'])['account_delivery']['ready'])
        a=self.prepare_order_account(o,credentials=False)
        self.assertEqual(self.try_deliver(o)[0],409)
        code,r=self.admin.call('/api/admin/accounts/credentials',{'id':a['id'],'version':0,'session_key':'TEST_INTERNAL_ONLY','confirmed':True,'password':'Test-admin-93751'})
        self.assertEqual(code,200,r);self.assertEqual(self.try_deliver(o)[0],409)
        for client,path in [(self.admin,'/api/admin/ops/attention'),(self.customer,'/api/ops/attention')]:
            self.assertTrue(any(x['kind']=='account_credentials_pending' and x['target']==a['id'] for x in client.call(path)[1]['attention']))
        self.assertFalse(any(x['target']==a['id'] for x in self.other.call('/api/ops/attention')[1]['attention']))
        a=next(x for x in self.admin.call('/api/admin/ops')[1]['accounts'] if x['id']==a['id'])
        self.prepare_login(a)
        self.assertTrue(self.order(o['id'])['account_delivery']['ready'])
        self.assertFalse(any(x['kind']=='account_credentials_pending' and x['target']==a['id'] for x in self.customer.call('/api/ops/attention')[1]['attention']))
        code,r=self.try_deliver(o);self.assertEqual(code,200,r)
        o=self.action(self.customer,r['order'],'confirm_receipt');self.assertEqual(o['status'],'completed')
        self.assertEqual(self.wallet_balance(),before)

    def test_62_every_account_product_must_be_ready(self):
        o=self.funded_order('62',['claude','gpt'])
        self.prepare_order_account(o,'claude')
        rows=self.order(o['id'])['account_delivery']['items']
        self.assertEqual({x['product_id']:x['ready'] for x in rows},{'claude':True,'gpt':False})
        self.assertEqual(self.try_deliver(o)[0],409)
        a=self.prepare_order_account(o,'gpt',credentials=False)
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(app.now()-1,a['id']))
        self.assertEqual(self.try_deliver(o)[0],409)
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(app.now()+86400,a['id']))
        code,r=self.admin.call('/api/admin/accounts/credentials',{'id':a['id'],'version':0,'platform_password':'TEST-GPT-PASSWORD','confirmed':True,'password':'Test-admin-93751'})
        self.assertEqual(code,200,r)
        self.assertEqual(self.try_deliver(o)[0],409)
        rows=self.order(o['id'])['account_delivery']['items']
        self.assertEqual({x['product_id']:x['ready'] for x in rows},{'claude':True,'gpt':False})
        self.assertIn('一键登录',next(x['reason'] for x in rows if x['product_id']=='gpt'))

    def test_63_receipt_confirmation_rechecks_current_account(self):
        o=self.funded_order('63');a=self.prepare_order_account(o)
        code,r=self.try_deliver(o);self.assertEqual(code,200,r);o=r['order']
        a=self.inventory_action(a,'disable')
        code,r=self.customer.call('/api/orders/'+o['id']+'/action',{'action':'confirm_receipt','version':o['version']})
        self.assertEqual(code,409,r);current=self.order(o['id'])
        self.assertEqual(current['status'],'delivered');self.assertEqual(current['version'],o['version'])
        self.assertEqual(len(current['events']),len(o['events']))

    def test_64_renewal_cannot_deliver_when_original_order_is_under_refund(self):
        a,o=self.renewal_fixture('64');r=self.renewal_order(o)
        a=self.inventory_action(a,'renew',order_id=r['id'],expires_on='2091-01-01')
        o=self.action(self.customer,o,'request_refund',reason='测试原订单争议')
        self.assertEqual(self.try_deliver(r)[0],409)

    def test_65_unreadable_credentials_never_mark_order_delivered(self):
        o=self.funded_order('65');a=self.prepare_order_account(o)
        with app.connect() as c:c.execute("UPDATE account_credentials SET encrypted='CORRUPTED-TEST-CIPHERTEXT' WHERE account_id=?",(a['id'],))
        self.assertEqual(self.try_deliver(o)[0],503)
        current=self.order(o['id']);self.assertEqual(current['status'],'paid');self.assertEqual(current['version'],o['version'])

    def test_66_password_only_never_completes_one_click_delivery(self):
        o=self.funded_order('66');a=self.prepare_order_account(o,credentials=False)
        code,r=self.admin.call('/api/admin/accounts/credentials',{'id':a['id'],'version':0,'platform_password':'TEST-PASSWORD-ONLY','mailbox_password':'TEST-MAILBOX-ONLY','confirmed':True,'password':'Test-admin-93751'})
        self.assertEqual(code,200,r);self.assertEqual(r['credentials']['customer_ready'],0)
        before=self.order(o['id']);balance=self.wallet_balance()
        code,r=self.try_deliver(o);self.assertEqual(code,409,r)
        after=self.order(o['id']);self.assertEqual(after['status'],before['status']);self.assertEqual(after['version'],before['version']);self.assertEqual(after['events'],before['events']);self.assertEqual(self.wallet_balance(),balance)
        mine=next(x for x in self.customer.call('/api/ops/accounts')[1]['accounts'] if x['id']==a['id']);self.assertFalse(mine['can_launch'])
        # Upgrading the same record enables both delivery and the customer's launch entry.
        a=next(x for x in self.admin.call('/api/admin/ops')[1]['accounts'] if x['id']==a['id']);self.prepare_login(a)
        self.assertTrue(self.order(o['id'])['account_delivery']['ready'])
        mine=next(x for x in self.customer.call('/api/ops/accounts')[1]['accounts'] if x['id']==a['id']);self.assertTrue(mine['can_launch'])
        self.assertEqual(self.try_deliver(o)[0],200)

if __name__=='__main__':unittest.main(verbosity=2)
