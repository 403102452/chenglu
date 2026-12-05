"""Incident-time financial flow using disposable DB, mail-free inventory and IPQS fixtures."""
import base64,json,os,time,unittest,uuid
from unittest.mock import patch
import claude_refunds
import client_reputation
import test_service_lifecycle as lifecycle
import test_workflow as base
from test_reputation_receipts import ipqs_raw
app=base.app


class Prorata(unittest.TestCase):
    def test_integer_rounding_and_boundaries(self):
        self.assertEqual(claude_refunds.prorate(10001,100,103,101),6667)
        self.assertEqual(claude_refunds.prorate(10001,100,103,100),10001)
        self.assertEqual(claude_refunds.prorate(0,100,103,102),0)
        for args in [(1,100,100,100),(1,100,103,103),(1,100,103,99),(1.0,100,103,101),(True,100,103,101),(-1,100,103,101)]:
            with self.assertRaises(app.operations.OpsError):claude_refunds.prorate(*args)


class ClaudeRefunds(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    order=lifecycle.Lifecycle.order
    action=lifecycle.Lifecycle.action
    new=lifecycle.Lifecycle.new
    pay=lifecycle.Lifecycle.pay
    license=lifecycle.Lifecycle.license
    device=lifecycle.Lifecycle.device

    def setUp(self):
        self.env=patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'1','CHENGLU_CLAUDE_REFUND_BASIS':'membership'});self.env.start()
        with app.connect() as c:c.execute('DELETE FROM rate_limits')
    def tearDown(self):self.env.stop()

    def fixture(self,wallet=True):
        order=self.new();self.pay(order,wallet);license=self.license(order);device=self.device(license)
        stamp=int(time.time())-10;start=stamp-1500;end=stamp+1500
        account='a_'+uuid.uuid4().hex;batch='b_'+uuid.uuid4().hex
        with app.connect() as c:
            c.execute('UPDATE client_licenses SET starts=? WHERE id=?',(start,license['id']))
            c.execute("UPDATE order_components SET starts=?,expires=? WHERE order_id=? AND kind!='software'",(start,end,order))
            c.execute('INSERT INTO mailbox_batches VALUES(?,?,?,?)',(batch,'fixture.test','claude',start))
            c.execute('INSERT INTO account_inventory(id,batch_id,email,product_id,status,expires_at,order_id,created_at) VALUES(?,?,?,?,?,?,?,?)',
                      (account,batch,account+'@fixture.test','claude','assigned',end,order,start))
            c.execute("INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,'assign','fixture',?)",(account,start))
        request={'ip':'1.1.1.1','reportId':str(uuid.uuid4()),'sourceDigest':'a'*64}
        # Simulated prior signed lookup, not a client supplied or backdated receipt.
        with patch('client_authority.time.time',return_value=stamp-120),app.connect() as c:
            envelope=app.client_authority.device_api(c,device['deviceToken'],'screening-reputation',request,app.DATA,client_reputation.evaluate(ipqs_raw(),request['ip']))
        receipt=json.loads(base64.b64decode(envelope['payload']))['id']
        return order,account,device,{'account_id':account,'receipt_id':receipt,'occurred_at':stamp,'reason':'synthetic ban report; verification pending'}

    def preview(self,order,body):
        code,result=self.action(order,'preview_claude_refund',**body);self.assertEqual(code,200,result);return result['quote']

    def submit(self,order,body):
        quote=self.preview(order,body)
        code,result=self.action(order,'claude_refund',**dict(body,policy=quote['policy'],basis=quote['basis'],quoted_cents=quote['quoted_cents'],confirmed=True))
        self.assertEqual(code,200,result);return next(r for r in result['order']['claude_refund_claims'] if r['state']=='requested')

    def retire(self,order,account):
        with app.connect() as c:
            c.execute("UPDATE account_inventory SET status='revoked' WHERE id=?",(account,))
            c.execute("INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,'revoke','synthetic upstream receipt',?)",(account,int(time.time())))
        for task in self.admin.call('/api/admin/upstream-tasks')[1]['tasks']:
            if task['order_id']!=order or task['state']=='completed':continue
            for version,state in [(1,'working'),(2,'completed')]:
                code,result=self.admin.call('/api/admin/upstream-tasks/update',dict(id=task['id'],version=version,state=state,note='synthetic',receipt='fixture-'+task['id'],confirmed=True))
                self.assertEqual(code,200,result)

    def finish(self,order,claim,**extra):
        data={'coverage_verified':True,'review_note':'synthetic review: ban, protection history, entitlement and terms checked','confirmed':True}
        if claim['basis']=='membership':data.update(refund_id=claim['component_refund_id'],amount_cents=claim['quoted_cents'],reference='refund-fixture-'+order);action='complete_component_refund'
        else:data.update(refund_reference='refund-fixture-'+order);action='refund'
        return self.action(order,action,True,**dict(data,**extra))

    def test_member_flow_locks_amount_requires_review_and_revoke_and_no_double_credit(self):
        order,account,device,body=self.fixture();quote=self.preview(order,body)
        self.assertEqual(quote['quoted_cents'],2500)
        claim=self.submit(order,body)
        self.assertEqual(self.order(order)['status'],'paid')
        self.assertEqual(self.finish(order,claim,coverage_verified=False)[0],409)
        self.assertEqual(self.finish(order,claim,amount_cents=2501)[0],409)
        self.assertEqual(self.finish(order,claim)[0],409)
        self.retire(order,account)
        code,result=self.finish(order,claim);self.assertEqual(code,200,result)
        self.assertEqual(result['order']['claude_refund_claims'][0]['state'],'completed')
        self.assertEqual({r['kind']:r['state'] for r in result['order']['components']},{'software':'active','network':'active','membership':'refunded'})
        self.assertEqual(self.finish(order,claim)[0],409)
        with app.connect() as c:
            self.assertEqual(c.execute("SELECT SUM(delta) FROM wallet_ledger WHERE kind='component_refund' AND reference=?",(claim['component_refund_id'],)).fetchone()[0],2500)

    def test_whole_order_refund_uses_locked_quote_and_invalidates_order(self):
        with patch.dict(os.environ,{'CHENGLU_CLAUDE_REFUND_BASIS':'order'}):
            order,account,device,body=self.fixture();claim=self.submit(order,body)
        self.assertEqual(claim['quoted_cents'],5000);self.assertEqual(self.order(order)['status'],'refund_requested')
        self.assertEqual(self.finish(order,claim,coverage_verified=False)[0],409)
        self.retire(order,account)
        code,result=self.finish(order,claim);self.assertEqual(code,200,result);self.assertEqual(result['order']['status'],'refunded')
        self.assertEqual(self.finish(order,claim)[0],409)
        with app.connect() as c:
            self.assertEqual(c.execute("SELECT SUM(delta) FROM wallet_ledger WHERE kind='order_refund' AND reference=?",(order,)).fetchone()[0],5000)

    def test_missing_policy_does_not_choose_a_refund_basis(self):
        order,_,_,body=self.fixture()
        with patch.dict(os.environ,{'CHENGLU_CLAUDE_REFUND_BASIS':''}):self.assertEqual(self.action(order,'preview_claude_refund',**body)[0],503)

    def test_preview_does_not_mutate_and_confirmed_amount_cannot_be_forged(self):
        order,_,_,body=self.fixture();version=self.order(order)['version'];quote=self.preview(order,body)
        self.assertEqual(self.order(order)['version'],version)
        self.assertEqual(self.order(order)['claude_refund_claims'],[])
        for patch_data in ({'quoted_cents':1},{'confirmed':False},{'basis':'order'},{'policy':'old'}):
            values=dict(body,policy=quote['policy'],basis=quote['basis'],quoted_cents=quote['quoted_cents'],confirmed=True);values.update(patch_data)
            self.assertEqual(self.action(order,'claude_refund',**values)[0],409)
        self.assertEqual(self.order(order)['claude_refund_claims'],[])

    def test_cross_owner_cross_account_cross_receipt_and_csrf(self):
        order,_,_,body=self.fixture();other,account,device,otherbody=self.fixture()
        values=dict(body,action='preview_claude_refund',version=self.order(order)['version'])
        self.assertEqual(self.other.call('/api/orders/'+order+'/action',values)[0],404)
        self.assertEqual(self.customer.call('/api/orders/'+order+'/action',values,{'X-CSRF-Token':'bad'})[0],403)
        for mutation in ({'account_id':account},{'receipt_id':otherbody['receipt_id']}):
            self.assertEqual(self.action(order,'preview_claude_refund',**dict(body,**mutation))[0],409)
        self.assertEqual(self.action(order,'preview_claude_refund',True,**body)[0],403)

    def test_free_unknown_expired_receipts_and_future_ban_cannot_quote(self):
        order,_,_,body=self.fixture()
        for stamp in (int(time.time())+100,int(time.time())-31*86400):
            self.assertEqual(self.action(order,'preview_claude_refund',**dict(body,occurred_at=stamp))[0],400)
        with app.connect() as c:
            c.execute("UPDATE client_reputation_receipts SET verdict='unknown' WHERE id=?",(body['receipt_id'],))
        self.assertEqual(self.action(order,'preview_claude_refund',**body)[0],409)

    def test_rejection_is_audited_and_allows_resubmission_before_upstream_work(self):
        order,_,_,body=self.fixture();claim=self.submit(order,body)
        code,result=self.action(order,'reject_component_refund',True,refund_id=claim['component_refund_id'],note='synthetic: more evidence needed',confirmed=True)
        self.assertEqual(code,200,result);self.assertEqual(result['order']['claude_refund_claims'][0]['state'],'rejected')
        new=self.submit(order,body);self.assertNotEqual(new['id'],claim['id'])

    def test_transaction_rolls_back_claim_and_financial_state_when_audit_fails(self):
        order,_,_,body=self.fixture();quote=self.preview(order,body)
        values=dict(body,policy=quote['policy'],basis=quote['basis'],quoted_cents=quote['quoted_cents'],confirmed=True)
        with patch.object(app.Handler,'event',side_effect=app.operations.OpsError('synthetic audit failure',503)):
            self.assertEqual(self.action(order,'claude_refund',**values)[0],503)
        order_state=self.order(order)
        self.assertEqual(order_state['claude_refund_claims'],[]);self.assertEqual(order_state['component_refunds'],[])
        self.assertTrue(all(r['state']=='active' for r in order_state['components']))

    def test_elapsed_review_time_does_not_reduce_quote_and_external_payment_is_not_a_wallet_credit(self):
        order,account,_,body=self.fixture(wallet=False);claim=self.submit(order,body);self.retire(order,account)
        with patch('claude_refunds.time.time',return_value=int(time.time())+1000):
            code,result=self.finish(order,claim)
        self.assertEqual(code,200,result);self.assertEqual(result['order']['component_refunds'][0]['amount_cents'],2500)
        with app.connect() as c:
            self.assertEqual(c.execute("SELECT COUNT(*) FROM wallet_ledger WHERE kind='component_refund' AND reference=?",(claim['component_refund_id'],)).fetchone()[0],0)
            self.assertIsNotNone(c.execute("SELECT 1 FROM money_receipts WHERE kind='component_refund' AND target=?",(claim['component_refund_id'],)).fetchone())

    def test_concurrent_settlement_credits_once(self):
        from concurrent.futures import ThreadPoolExecutor
        order,account,_,body=self.fixture();claim=self.submit(order,body);self.retire(order,account)
        payload={'action':'complete_component_refund','version':self.order(order)['version'],'refund_id':claim['component_refund_id'],
                 'amount_cents':claim['quoted_cents'],'confirmed':True,'reference':'concurrent-'+order,
                 'coverage_verified':True,'review_note':'synthetic reviewed evidence'}
        with ThreadPoolExecutor(max_workers=2) as pool:
            results=list(pool.map(lambda _:self.admin.call('/api/admin/orders/'+order+'/action',payload),range(2)))
        self.assertEqual(sorted(code for code,_ in results),[200,409])
        with app.connect() as c:
            row=c.execute("SELECT COUNT(*),SUM(delta) FROM wallet_ledger WHERE kind='component_refund' AND reference=?",(claim['component_refund_id'],)).fetchone()
            self.assertEqual(tuple(row),(1,2500))

    def test_failed_settlement_audit_rolls_back_money_and_all_states(self):
        order,account,_,body=self.fixture();claim=self.submit(order,body);self.retire(order,account)
        with patch.object(app.Handler,'event',side_effect=app.operations.OpsError('synthetic audit failure',503)):
            self.assertEqual(self.finish(order,claim)[0],503)
        state=self.order(order)
        self.assertEqual(state['claude_refund_claims'][0]['state'],'requested')
        self.assertEqual(state['component_refunds'][0]['state'],'requested')
        with app.connect() as c:
            self.assertEqual(c.execute("SELECT COUNT(*) FROM wallet_ledger WHERE kind='component_refund' AND reference=?",(claim['component_refund_id'],)).fetchone()[0],0)
        self.assertEqual(self.finish(order,claim)[0],200)

    def test_free_receipt_cannot_be_promoted_to_guarantee_evidence(self):
        order,_,device,body=self.fixture()
        request={'ip':'1.1.1.1','reportId':str(uuid.uuid4()),'sourceDigest':'b'*64}
        with patch('client_authority.time.time',return_value=body['occurred_at']-60),app.connect() as c:
            envelope=app.client_authority.device_api(c,device['deviceToken'],'screening-reputation',request,app.DATA,
                {'verdict':'passed','reason':'synthetic free result','provider':'public-feeds','policyVersion':'public-feeds-v1','evidenceType':'public-feed-screening'})
        receipt=json.loads(base64.b64decode(envelope['payload']))['id']
        code,result=self.action(order,'preview_claude_refund',**dict(body,receipt_id=receipt))
        self.assertEqual(code,409,result)
        code,result=self.action(order,'claude_refund_options',occurred_at=body['occurred_at'])
        self.assertEqual(code,200,result);self.assertNotIn(receipt,[r['id'] for r in result['receipts']])
        self.assertEqual(self.order(order)['claude_refund_claims'],[])

    def test_retired_account_and_expired_receipt_cannot_quote_but_later_device_revocation_preserves_claim_evidence(self):
        order,account,device,body=self.fixture()
        with app.connect() as c:c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(device['deviceId'],))
        self.assertEqual(self.preview(order,body)['quoted_cents'],2500)
        with app.connect() as c:c.execute("INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,'revoke','prior withdrawal',?)",(account,body['occurred_at']-1))
        self.assertEqual(self.action(order,'preview_claude_refund',**body)[0],409)
        with app.connect() as c:
            c.execute("DELETE FROM inventory_events WHERE account_id=? AND action='revoke'",(account,))
            c.execute('UPDATE client_reputation_receipts SET expires_at=? WHERE id=?',(body['occurred_at']*1000,body['receipt_id']))
        self.assertEqual(self.action(order,'preview_claude_refund',**body)[0],409)

    def test_renewal_requires_its_account_term_and_root_waits_for_paid_extensions(self):
        root,account,_,body=self.fixture()
        with app.connect() as c:c.execute("UPDATE orders SET status='delivered' WHERE id=?",(root,))
        renewal=self.new('renew-pro-month',root);self.pay(renewal)
        stamp=body['occurred_at']
        with app.connect() as c:
            c.execute("UPDATE order_components SET starts=?,expires=? WHERE order_id=?",(stamp-500,stamp+500,renewal))
            c.execute('INSERT INTO account_renewals(account_id,order_id,product_id,previous_expires_at,expires_at,created_at) VALUES(?,?,?,?,?,?)',
                      (account,renewal,'claude',stamp-500,stamp+500,stamp-500))
        self.assertEqual(self.action(root,'preview_claude_refund',**body)[0],409)
        self.assertEqual(self.preview(renewal,body)['quoted_cents'],3000)
        reverse={'id':account,'version':1,'action':'reverse_renewal','order_id':renewal,'evidence':'synthetic supplier rollback receipt'}
        self.assertEqual(self.admin.call('/api/admin/ops/account',reverse)[0],409)
        with app.connect() as c:c.execute('UPDATE account_renewals SET previous_expires_at=? WHERE order_id=?',(stamp+1,renewal))
        self.assertEqual(self.action(renewal,'preview_claude_refund',**body)[0],409)
        with app.connect() as c:c.execute('UPDATE account_renewals SET previous_expires_at=? WHERE order_id=?',(stamp-500,renewal))
        claim=self.submit(renewal,body)
        self.assertEqual(self.finish(renewal,claim)[0],409)
        code,result=self.admin.call('/api/admin/ops/account',reverse);self.assertEqual(code,200,result)
        for task in self.admin.call('/api/admin/upstream-tasks')[1]['tasks']:
            if task['order_id']!=renewal:continue
            for version,state in [(1,'working'),(2,'completed')]:
                code,result=self.admin.call('/api/admin/upstream-tasks/update',dict(id=task['id'],version=version,state=state,note='synthetic renewal reversal',receipt='renewal-'+task['id'],confirmed=True))
                self.assertEqual(code,200,result)
        code,result=self.finish(renewal,claim);self.assertEqual(code,200,result)
        with app.connect() as c:
            account_row=c.execute('SELECT * FROM account_inventory WHERE id=?',(account,)).fetchone()
            self.assertEqual(account_row['status'],'assigned');self.assertEqual(account_row['expires_at'],stamp-500)
        self.assertEqual({r['kind']:r['state'] for r in self.order(root)['components']},{'software':'active','network':'active','membership':'active'})


if __name__=='__main__':unittest.main()
