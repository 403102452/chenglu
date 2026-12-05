import importlib.util, json, unittest, sys
from pathlib import Path
import test_workflow as base
app=base.app
spec=importlib.util.spec_from_file_location('mailboxes',Path(__file__).resolve().parents[1]/'scripts/provision_mailboxes.py')
mailboxes=importlib.util.module_from_spec(spec);spec.loader.exec_module(mailboxes)

class ExtendedWorkflow(base.Workflow):
    def fund(self,reference,amount=50000):
        code,r=self.admin.call('/api/admin/settings',{'contactUrl':'','contactLabel':'客服','macDownloadUrl':'','clientVersion':'0.1.0','paymentInstructions':'仅测试，请勿真实付款'});self.assertEqual(code,200,r)
        code,r=self.customer.call('/api/ops/topups',{'amount_cents':amount,'payment_reference':reference,'request_key':reference});self.assertEqual(code,200,r)
        self.assertEqual(self.admin.call('/api/admin/ops/topup',{'id':r['id'],'action':'approve','note':'测试核实','receipt':reference})[0],200)
        return r['id']
    def wallet_balance(self):return self.customer.call('/api/ops/wallet')[1]['balance_cents']
    def batch(self,key):
        code,r=self.admin.call('/api/admin/ops/batches',{'domain':'qa.example.com','prefix':'client','product_id':'claude','count':2,'request_key':key});self.assertEqual(code,200,r)
        rows=self.admin.call('/api/admin/ops')[1]['accounts'];return r['id'],[a for a in rows if a['batch_id']==r['id']]
    def inventory_action(self,a,action,**kwargs):
        code,r=self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':action,'evidence':'测试验收记录',**kwargs});self.assertEqual(code,200,r)
        return next(r for r in self.admin.call('/api/admin/ops')[1]['accounts'] if r['id']==a['id'])
    def test_11_wallet_purchase_refund_and_receipt_dedupe(self):
        before=self.wallet_balance();topup=self.fund('TEST-WALLET-11');self.assertEqual(self.wallet_balance(),before+50000)
        self.assertEqual(self.admin.call('/api/admin/ops/topup',{'id':topup,'action':'approve','note':'duplicate','receipt':'TEST-WALLET-11'})[0],409)
        code,r=self.customer.call('/api/ops/topups',{'amount_cents':50000,'payment_reference':'another','request_key':'other-topup-11'});self.assertEqual(code,200)
        self.assertEqual(self.admin.call('/api/admin/ops/topup',{'id':r['id'],'action':'approve','note':'duplicate receipt','receipt':'TEST-WALLET-11'})[0],409)
        o=self.quoted();o=self.action(self.customer,o,'accept_quote');o=self.action(self.customer,o,'wallet_pay',payment_source='external');self.assertEqual(o['payment_source'],'wallet');self.assertEqual(o['status'],'paid');self.assertEqual(self.wallet_balance(),before+30100)
        self.assertEqual(self.customer.call('/api/orders/'+o['id']+'/action',{'action':'wallet_pay','version':o['version']})[0],409)
        o=self.action(self.customer,o,'request_refund',reason='测试余额退款');o=self.action(self.admin,o,'refund');self.assertEqual(self.wallet_balance(),before+50000);self.assertIn('余额',o['refund_reference'])
    def test_12_withdrawal_hold_reject_and_complete(self):
        self.fund('TEST-WALLET-12');start=self.wallet_balance()
        code,r=self.customer.call('/api/ops/withdrawals',{'amount_cents':1000,'note':'测试退款'});self.assertEqual(code,200,r);ident=r['id'];self.assertEqual(self.wallet_balance(),start-1000)
        self.assertEqual(self.customer.call('/api/ops/withdrawals',{'amount_cents':1000,'note':'double'})[0],409)
        self.assertEqual(self.admin.call('/api/admin/ops/withdrawal',{'id':ident,'action':'reject','note':'退回测试'})[0],200);self.assertEqual(self.wallet_balance(),start)
        code,r=self.customer.call('/api/ops/withdrawals',{'amount_cents':1000,'note':'重新测试'});self.assertEqual(code,200)
        self.assertEqual(self.admin.call('/api/admin/ops/withdrawal',{'id':r['id'],'action':'complete','note':'实际退款测试记录','receipt':'TEST-REFUND-12'})[0],200);self.assertEqual(self.wallet_balance(),start-1000)
    def test_13_inventory_transitions_and_single_assignment(self):
        ident,rows=self.batch('inventory-13');a=rows[0]
        self.assertEqual(self.customer.call('/api/admin/ops')[0],403)
        self.assertEqual(self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':'assign','order_id':'unknown','evidence':'bad'})[0],409)
        a=self.inventory_action(a,'mailbox_ready',provider_reference='TEST-MAILBOX');a=self.inventory_action(a,'platform_ready',expires_on='2099-01-01')
        self.fund('TEST-WALLET-13');o=self.quoted();o=self.action(self.customer,o,'accept_quote');o=self.action(self.customer,o,'wallet_pay');a=self.inventory_action(a,'assign',order_id=o['id']);self.assertEqual(a['status'],'assigned')
        self.assertEqual(self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':'assign','order_id':o['id'],'evidence':'again'})[0],409)
        mine=self.customer.call('/api/ops/accounts')[1]['accounts'];self.assertTrue(any(v['id']==a['id'] for v in mine));self.assertFalse(any(v['id']==a['id'] for v in self.other.call('/api/ops/accounts')[1]['accounts']))
        o=self.action(self.customer,o,'request_refund',reason='测试已分配账号退款')
        self.assertEqual(self.admin.call('/api/admin/orders/'+o['id']+'/action',{'action':'refund','version':o['version']})[0],409)
        a=self.inventory_action(a,'disable')
        self.assertEqual(self.admin.call('/api/admin/orders/'+o['id']+'/action',{'action':'refund','version':o['version']})[0],409)
        a=self.inventory_action(a,'revoke');o=self.action(self.admin,o,'refund');self.assertEqual(o['status'],'refunded')
    def test_14_quote_history_and_idempotency_conflict(self):
        o=self.quoted();o=self.action(self.admin,o,'quote',amount_cents=29900,plan='修订方案',payment_info='测试',valid_days=7);self.assertEqual(len(o['quote_history']),2);self.assertEqual(o['quote_history'][0]['amount_cents'],19900)
        body={'products':['gpt'],'notes':'a','request_key':'payload-conflict'};self.assertEqual(self.customer.call('/api/orders',body)[0],200);body['products']=['muse'];self.assertEqual(self.customer.call('/api/orders',body)[0],409)
    def test_15_mailbox_dryrun_success_and_resume(self):
        ident,rows=self.batch('provider-15')
        class Fake:
            def __init__(self):self.created={};self.calls=0
            def domain(self,d):return {'activated_at':'yes','can_receive':True}
            def mailbox(self,d,l):return self.created.get(l)
            def create(self,d,l,n,r):self.calls+=1;self.created[l]={'address':l+'@'+d,'name':n};return self.created[l]
        fake=Fake();result=mailboxes.run_batch(app.connect,ident,None,None);self.assertEqual(result['mode'],'dry-run');self.assertEqual(fake.calls,0)
        result=mailboxes.run_batch(app.connect,ident,fake,'operator@example.test',True,0);self.assertEqual(fake.calls,2);self.assertTrue(all(r['status']=='mailbox_created' for r in result['results']))
        result=mailboxes.run_batch(app.connect,ident,fake,'operator@example.test',True,0);self.assertEqual(fake.calls,2);self.assertEqual(result['results'],[])
    def test_16_mailbox_conflict_stops_without_takeover(self):
        ident,rows=self.batch('provider-16')
        class Existing:
            def domain(self,d):return {'activated_at':'yes','can_receive':True}
            def mailbox(self,d,l):return {'address':l+'@'+d,'name':'Not ours'}
            def create(self,*args):raise AssertionError('Must not create or take over')
        result=mailboxes.run_batch(app.connect,ident,Existing(),'operator@example.test',True,0);self.assertEqual(len(result['results']),1);self.assertEqual(result['results'][0]['status'],'needs_review')
        with app.connect() as c:self.assertEqual(c.execute("SELECT COUNT(*) FROM account_inventory WHERE batch_id=? AND status='mailbox_pending'",(ident,)).fetchone()[0],2)
    def test_17_insufficient_balance_and_cross_user_permissions(self):
        self.assertEqual(self.other.call('/api/ops/withdrawals',{'amount_cents':99999999,'note':'insufficient'})[0],400)
        self.assertEqual(self.other.call('/api/admin/ops/batches',{'domain':'example.com'})[0],403)
        self.assertEqual(self.other.call('/api/admin/ops/topup',{'id':'none'})[0],403)
        self.assertNotIn('paymentInstructions',self.other.call('/api/products')[1]['settings'])
        self.assertEqual(self.customer.call('/api/ops/topups',{'amount_cents':True,'payment_reference':'bad','request_key':'bad-amount'})[0],400)

    def test_18_expiry_alert_scope_and_recovery(self):
        ident,rows=self.batch('attention-18');a=rows[0]
        a=self.inventory_action(a,'mailbox_ready',provider_reference='TEST-ALERT-MAILBOX')
        a=self.inventory_action(a,'platform_ready',expires_on='2099-01-01')
        self.fund('TEST-WALLET-18');o=self.quoted();o=self.action(self.customer,o,'accept_quote');o=self.action(self.customer,o,'wallet_pay')
        a=self.inventory_action(a,'assign',order_id=o['id'])
        def alerts(client=self.customer,path='/api/ops/attention'):
            code,r=client.call(path);self.assertEqual(code,200,r);return [i for i in r['attention'] if i['target']==a['id']]
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(app.now()+3600,a['id']))
        self.assertEqual(alerts()[0]['kind'],'account_expiring')
        self.assertEqual(alerts(self.other),[])
        self.assertEqual(self.customer.call('/api/admin/ops/attention')[0],403)
        self.assertEqual(alerts(self.admin,'/api/admin/ops/attention')[0]['kind'],'account_expiring')
        # An administrator visiting the customer portal still sees only their own records.
        self.assertEqual(alerts(self.admin),[])
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(app.now()-1,a['id']))
        self.assertEqual(alerts()[0]['kind'],'account_expired')
        a=self.inventory_action(a,'disable');self.assertEqual(alerts()[0]['kind'],'account_issue')
        a=self.inventory_action(a,'revoke');self.assertEqual(alerts(),[])
        self.assertEqual(self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':'disable','evidence':'invalid regression'})[0],409)

    def test_19_attention_updates_after_business_actions(self):
        o=self.quoted()
        def order_alerts():return [i for i in self.customer.call('/api/ops/attention')[1]['attention'] if i['target']==o['id']]
        self.assertEqual(order_alerts()[0]['kind'],'order_quoted')
        with app.connect() as c:c.execute('UPDATE orders SET quote_expires=? WHERE id=?',(app.now()-1,o['id']))
        self.assertEqual(order_alerts()[0]['kind'],'quote_expired')
        o=self.action(self.admin,o,'quote',amount_cents=19900,plan='已更新方案',payment_info='测试',valid_days=7)
        self.assertEqual(order_alerts()[0]['kind'],'order_quoted')
        o=self.action(self.customer,o,'cancel');self.assertEqual(order_alerts(),[])
        code,r=self.customer.call('/api/ops/topups',{'amount_cents':100,'payment_reference':'attention-19','request_key':'attention-19'});self.assertEqual(code,200)
        ident=r['id'];pending=lambda:[i for i in self.customer.call('/api/ops/attention')[1]['attention'] if i['target']==ident]
        self.assertEqual(len(pending()),1)
        self.assertEqual(self.admin.call('/api/admin/ops/topup',{'id':ident,'action':'reject','note':'测试退回'})[0],200)
        self.assertEqual(pending(),[])

    def renewal_fixture(self,key):
        self.fund('TEST-RENEW-'+key,200000)
        _,rows=self.batch('renew-'+key)
        a=self.inventory_action(rows[0],'mailbox_ready',provider_reference='TEST-RENEW')
        a=self.inventory_action(a,'platform_ready',expires_on='2090-01-01')
        o=self.quoted();o=self.action(self.customer,o,'accept_quote');o=self.action(self.customer,o,'wallet_pay')
        a=self.inventory_action(a,'assign',order_id=o['id'])
        self.prepare_login(a)
        o=self.action(self.admin,o,'deliver',delivery='测试原账号交付')
        return a,o
    def renewal_order(self,o):
        code,r=self.customer.call('/api/orders',{'products':['claude'],'notes':'续费测试','renewal_of':o['id'],'request_key':app.uid('renew_')});self.assertEqual(code,200,r)
        new=self.order(r['id']);new=self.action(self.admin,new,'quote',amount_cents=1000,plan='续期一年测试',payment_info='测试余额',valid_days=7)
        new=self.action(self.customer,new,'accept_quote');return self.action(self.customer,new,'wallet_pay')
    def test_20_renewal_delivery_and_refund_closure(self):
        a,o=self.renewal_fixture('20');old=a['expires_at'];r=self.renewal_order(o)
        self.assertEqual(self.admin.call('/api/admin/orders/'+r['id']+'/action',{'action':'deliver','version':r['version'],'delivery':'尚未实际续期'})[0],409)
        a=self.inventory_action(a,'renew',order_id=r['id'],expires_on='2091-01-01');self.assertGreater(a['expires_at'],old)
        self.assertEqual(self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':'renew','order_id':r['id'],'expires_on':'2092-01-01','evidence':'duplicate'})[0],409)
        mine=next(x for x in self.customer.call('/api/ops/accounts')[1]['accounts'] if x['id']==a['id'])
        self.assertEqual(mine['renewals'][0]['order_id'],r['id']);self.assertNotIn('evidence',mine)
        self.assertFalse(any(x['id']==a['id'] for x in self.other.call('/api/ops/accounts')[1]['accounts']))
        r=self.action(self.admin,r,'deliver',delivery='实际续期已登记');r=self.action(self.customer,r,'confirm_receipt')
        before=self.wallet_balance();r=self.action(self.customer,r,'request_refund',reason='测试续费退款')
        self.assertEqual(self.admin.call('/api/admin/orders/'+r['id']+'/action',{'action':'refund','version':r['version']})[0],409)
        a=self.inventory_action(a,'reverse_renewal',order_id=r['id']);self.assertEqual(a['expires_at'],old);self.assertEqual(a['status'],'assigned')
        self.assertEqual(self.admin.call('/api/admin/orders/'+r['id']+'/action',{'action':'reject_refund','version':r['version'],'note':'已撤权不能恢复'})[0],409)
        r=self.action(self.admin,r,'refund');self.assertEqual(self.wallet_balance(),before+1000)
        self.assertEqual(a['renewals'][0]['status'],'reversed')
    def test_21_renewal_rejects_wrong_owner_source_and_shortening(self):
        a,o=self.renewal_fixture('21');r=self.renewal_order(o)
        body={'id':a['id'],'version':a['version'],'action':'renew','order_id':r['id'],'expires_on':'2089-01-01','evidence':'TEST'}
        self.assertEqual(self.admin.call('/api/admin/ops/account',body)[0],400)
        self.assertEqual(self.customer.call('/api/admin/ops/account',body)[0],403)
        with app.connect() as c:
            other_id=c.execute("SELECT id FROM users WHERE email='other@example.test'").fetchone()[0]
            c.execute('UPDATE orders SET user_id=? WHERE id=?',(other_id,r['id']))
        body['expires_on']='2091-01-01';self.assertEqual(self.admin.call('/api/admin/ops/account',body)[0],409)
        self.assertEqual(self.customer.call('/api/orders',{'products':['gpt'],'notes':'不匹配','renewal_of':o['id'],'request_key':'wrong-renew-product'})[0],400)
        unpaid=self.create();body['order_id']=unpaid['id'];self.assertEqual(self.admin.call('/api/admin/ops/account',body)[0],409)
    def test_22_multiple_renewals_reverse_in_order(self):
        a,o=self.renewal_fixture('22');first=self.renewal_order(o)
        a=self.inventory_action(a,'renew',order_id=first['id'],expires_on='2091-01-01')
        first=self.action(self.admin,first,'deliver',delivery='第一次续期')
        second=self.renewal_order(first);a=self.inventory_action(a,'renew',order_id=second['id'],expires_on='2092-01-01')
        first=self.action(self.customer,first,'request_refund',reason='测试倒序退款')
        self.assertEqual(self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':'reverse_renewal','order_id':first['id'],'evidence':'不能覆盖后续期限'})[0],409)
        o=self.action(self.customer,o,'request_refund',reason='测试原单退款保护');a=self.inventory_action(a,'revoke')
        self.assertEqual(self.admin.call('/api/admin/orders/'+o['id']+'/action',{'action':'refund','version':o['version']})[0],409)
        second=self.action(self.customer,second,'request_refund',reason='先处理最新续费')
        a=self.inventory_action(a,'reverse_renewal',order_id=second['id']);second=self.action(self.admin,second,'refund')
        a=self.inventory_action(a,'reverse_renewal',order_id=first['id']);first=self.action(self.admin,first,'refund')
        o=self.action(self.admin,o,'refund');self.assertEqual(o['status'],'refunded')

if __name__=='__main__':unittest.main(verbosity=2)
