"""One isolated chain through supply, wallet, delivery, native login and refund.
External registration, payment and mail are explicitly synthetic fixtures.
"""
import json,time,unittest
from unittest.mock import patch
import test_workflow as base
import test_operations as ops
import test_supply_automation as supply
import account_login
app=base.app

class OneClickLifecycle(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    batch=supply.SupplyAutomation.batch
    enqueue=supply.SupplyAutomation.enqueue
    claim=supply.SupplyAutomation.claim
    payload=supply.SupplyAutomation.payload
    fund=ops.ExtendedWorkflow.fund
    inventory_action=ops.ExtendedWorkflow.inventory_action
    wallet_balance=ops.ExtendedWorkflow.wallet_balance
    create=base.Workflow.create
    order=base.Workflow.order
    action=base.Workflow.action
    def account(self,ident):return next(a for a in self.admin.call('/api/admin/ops')[1]['accounts'] if a['id']==ident)
    def test_supply_wallet_delivery_login_refund(self):
        secret=app.DATA/'synthetic-mail';secret.write_text('TEST-ONLY-GMAIL');secret.chmod(0o600)
        cfg={'mail':{'provider':'cloudflare','domain':'qa.example.com','forward_to':'owner@example.test'},'pickup':{'customer_login_enabled':True,'imap_host':'imap.gmail.com','forwarded':{'domain':'qa.example.com','login_address':'owner@example.test','password_file':str(secret),'allowed_senders':{'claude':['login@example.test']}}}}
        with patch('integration_config.load',return_value=cfg):
            batch,ident=self.batch();self.enqueue(batch);task=self.claim()
            code,result=self.admin.call('/api/admin/supply/complete',self.payload(task));self.assertEqual(code,200,result)
            account=self.account(ident);self.assertEqual(account['status'],'registered_pending_subscription');self.assertFalse(account['credentials']['customer_ready'])
            # Actual transfers are outside this fixture. A unique synthetic receipt credits the ledger once.
            self.fund('TEST-ONE-CLICK-RECEIPT',100000);self.assertEqual(self.wallet_balance(),100000)
            order=self.create();order=self.action(self.admin,order,'quote',amount_cents=19900,plan='测试：成品账号，客户端自动登录',payment_info='仅合成收款',valid_days=7)
            order=self.action(self.customer,order,'accept_quote');order=self.action(self.customer,order,'wallet_pay');self.assertEqual(self.wallet_balance(),80100)
            self.assertFalse(order['account_delivery']['ready'])
            account=self.inventory_action(account,'platform_ready',expires_on='2099-01-01')
            account=self.inventory_action(account,'assign',order_id=order['id'])
            self.assertFalse(self.order(order['id'])['account_delivery']['ready'])
            before=self.order(order['id'])
            code,result=self.admin.call('/api/admin/orders/'+order['id']+'/action',{'action':'deliver','version':order['version'],'delivery':'不应提前交付'})
            self.assertEqual(code,409,result);self.assertEqual(self.order(order['id'])['events'],before['events'])
            code,result=self.admin.call('/api/admin/accounts/credentials',{'id':ident,'version':account['credentials']['version'],'session_key':'TEST_PRIVATE_SESSION','email_login':True,'client_login':True,'confirmed':True,'password':'Test-admin-93751'});self.assertEqual(code,200,result)
            order=self.action(self.admin,order,'start_delivery');order=self.action(self.admin,order,'deliver',delivery='测试验收：账号已分配，可从客户端使用')
            order=self.action(self.customer,order,'confirm_receipt');self.assertEqual(order['status'],'completed')
            mine=next(a for a in self.customer.call('/api/ops/accounts')[1]['accounts'] if a['id']==ident);self.assertTrue(mine['can_launch']);self.assertNotIn('TEST_PRIVATE_SESSION',json.dumps(mine))
            self.assertEqual(self.other.call('/api/ops/accounts/launch/start',{'id':ident})[0],404)
            code,handoff=self.customer.call('/api/ops/accounts/launch/start',{'id':ident});self.assertEqual(code,200,handoff)
            native=base.Client(self.base);code,claim=native.call('/api/client/account-login/claim',{'ticket':handoff['ticket']});self.assertEqual(code,200,claim)
            headers={'Authorization':'Bearer '+claim['access_token']}
            with patch.object(account_login,'read_email',return_value={'code':'654321','display_until':int(time.time())+60}) as reader:
                code,mail=native.call('/api/client/account-login/mail',{},headers);self.assertEqual(code,200,mail);self.assertEqual(mail['code'],'654321');self.assertEqual(reader.call_args.args[0],account['email'])
            self.assertEqual(native.call('/api/client/account-login/report',{'state':'ready','verified_email':account['email']},headers)[0],200)
            attempt=next(x for x in self.admin.call('/api/admin/account-login-attempts')[1]['attempts'] if x['account_id']==ident);self.assertEqual(attempt['state'],'ready')
            # Refund immediately revokes native access, before admin performs the actual account revocation.
            order=self.action(self.customer,order,'request_refund',reason='测试完整退款与撤权')
            self.assertEqual(native.call('/api/client/account-login/status',{},headers)[0],403)
            mine=next(a for a in self.customer.call('/api/ops/accounts')[1]['accounts'] if a['id']==ident);self.assertFalse(mine['can_launch'])
            account=self.inventory_action(self.account(ident),'disable');account=self.inventory_action(account,'revoke')
            order=self.action(self.admin,order,'refund');self.assertEqual(order['status'],'refunded');self.assertEqual(self.wallet_balance(),100000)
            self.assertEqual(self.admin.call('/api/admin/orders/'+order['id']+'/action',{'action':'refund','version':order['version']})[0],409)
            self.assertEqual(self.wallet_balance(),100000)
            with app.connect() as c:
                ledger=[dict(x) for x in c.execute('SELECT kind,delta,reference FROM wallet_ledger')]
                self.assertEqual(sum(x['delta'] for x in ledger),100000)
                self.assertEqual(sum(x['kind']=='order_refund' for x in ledger),1)
                audit=json.dumps([tuple(x) for x in c.execute('SELECT * FROM audit')]);self.assertNotIn('654321',audit);self.assertNotIn('TEST_PRIVATE_SESSION',audit)

if __name__=='__main__':unittest.main(verbosity=2)
