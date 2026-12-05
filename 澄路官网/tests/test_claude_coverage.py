"""Actual device HTTP/SQLite/signatures with synthetic reputation; no real network."""
import base64,copy,json,os,time,unittest,uuid
from unittest.mock import patch
from cryptography.hazmat.primitives.serialization import load_pem_public_key
import claude_coverage as coverage
import client_reputation
from test_reputation_receipts import ipqs_raw
import test_claude_refunds as refunds
import test_workflow as base
app=base.app

class ClaudeCoverage(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    order=refunds.ClaudeRefunds.order
    action=refunds.ClaudeRefunds.action
    new=refunds.ClaudeRefunds.new
    pay=refunds.ClaudeRefunds.pay
    license=refunds.ClaudeRefunds.license
    device=refunds.ClaudeRefunds.device
    fixture=refunds.ClaudeRefunds.fixture
    preview=refunds.ClaudeRefunds.preview
    submit=refunds.ClaudeRefunds.submit
    finish=refunds.ClaudeRefunds.finish
    retire=refunds.ClaudeRefunds.retire
    def setUp(self):
        self.env=patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'1','CHENGLU_CLAUDE_REFUND_BASIS':'membership'});self.env.start();self.addCleanup(self.env.stop)
        with app.connect() as c:c.execute('DELETE FROM rate_limits')
        self.now=int(time.time()*1000)-60000
        with app.connect() as c:
            prior=c.execute('SELECT MAX(created_at) FROM claude_coverage_policies').fetchone()[0]
        if prior is not None:self.now=max(self.now,prior+1)
        self.configure(False)
    def configure(self,enabled=True,**extra):
        current=self.admin.call('/api/admin/claude-coverage/policy')[1]
        data=dict(revision=current['revision'],enabled=enabled,confirmed=True)
        if enabled:data.update(sampleSeconds=20,leaseSeconds=60,terms='Synthetic terms: device reports; manual review; preserve granted window.',basis='membership')
        data.update(extra)
        with patch.object(coverage,'stamp',return_value=self.now):code,result=self.admin.call('/api/admin/claude-coverage/policy',data)
        self.assertEqual(code,200,result);return result
    def body(self):
        order,account,device,claim=self.fixture();policy=self.configure()['policy'];self.now+=1
        body={'requestId':str(uuid.uuid4()),'policyId':policy['id'],'accepted':True,'orderId':order,'accountId':account,'receiptId':claim['receipt_id'],
              'observation':{'phase':'protected','generation':str(uuid.uuid4()),'exitIPv4':'1.1.1.1','sourceDigest':'a'*64,'observedAt':self.now,'conflictFree':True,'claudeReachable':True}}
        return order,account,device,claim,body
    def call(self,device,path,data,at=None,headers=None):
        with patch.object(coverage,'stamp',return_value=self.now if at is None else at):
            return base.Client(self.base).call('/api/client/device/coverage/'+path,data,headers={'Authorization':'Bearer '+device['deviceToken'],**(headers or {})})
    def decoded(self,result):
        env=result['data'];raw=base64.b64decode(env['payload']);load_pem_public_key(app.client_authority.public_key(app.DATA).encode()).verify(base64.b64decode(env['signature']),raw)
        return json.loads(raw)
    def enrolled(self):
        o,a,d,claim,body=self.body();code,r=self.call(d,'enroll',body);self.assertEqual(code,200,r);return o,a,d,claim,body,self.decoded(r)['coverage'],r
    def pulse(self,body,row,at,seq=1,**observation):
        return {'requestId':str(uuid.uuid4()),'coverageId':row['id'],'sequence':seq,'receiptId':body['receiptId'],'observation':dict(body['observation'],observedAt=at,**observation)}
    def test_disabled_until_explicit_versioned_policy_and_no_default_money_basis(self):
        _,_,d,_,body=self.body();self.configure(False)
        self.assertEqual(self.call(d,'enroll',body)[0],409)
        code,result=self.call(d,'status',{'nonce':str(uuid.uuid4())});self.assertEqual(code,200);self.assertFalse(self.decoded(result)['configuration']['enabled'])
        with patch.dict(os.environ,{'CHENGLU_CLAUDE_REFUND_BASIS':''}):
            p=self.admin.call('/api/admin/claude-coverage/policy')[1]
            self.assertEqual(self.admin.call('/api/admin/claude-coverage/policy',dict(revision=p['revision'],enabled=True,confirmed=True,sampleSeconds=20,leaseSeconds=60,terms='fixture',basis='membership'))[0],503)
    def test_admin_role_csrf_optimistic_version_and_bounds(self):
        p=self.configure();data={'revision':p['revision'],'enabled':False,'confirmed':True}
        self.assertEqual(self.customer.call('/api/admin/claude-coverage/policy',data)[0],403)
        self.assertEqual(self.admin.call('/api/admin/claude-coverage/policy',data,headers={'X-CSRF-Token':'bad'})[0],403)
        for bad in ({'revision':-1},{'confirmed':False},{'extra':'SECRET'}):
            self.assertIn(self.admin.call('/api/admin/claude-coverage/policy',dict(data,**bad))[0],(400,409))
        for sample,lease in [(True,60),(0,60),(301,900),(20,20),(20,901)]:
            invalid=dict(data,enabled=True,sampleSeconds=sample,leaseSeconds=lease,terms='fixture',basis='membership')
            self.assertEqual(self.admin.call('/api/admin/claude-coverage/policy',invalid)[0],400)
    def test_admin_projection_requires_admin_and_never_creates_policy(self):
        self.assertEqual(base.Client(self.base).call('/api/admin/claude-coverage')[0],401)
        self.assertEqual(self.customer.call('/api/admin/claude-coverage')[0],403)
        with app.connect() as c:before=c.execute('SELECT COUNT(*) FROM claude_coverage_policies').fetchone()[0]
        with patch.dict(os.environ,{'CHENGLU_CLAUDE_REFUND_BASIS':''}):
            code,result=self.admin.call('/api/admin/claude-coverage')
        self.assertEqual(code,200,result);self.assertIsNone(result['configuredBasis']);self.assertFalse(result['configuration']['enabled'])
        with app.connect() as c:self.assertEqual(c.execute('SELECT COUNT(*) FROM claude_coverage_policies').fetchone()[0],before)
    def test_admin_history_preserves_terms_after_disable_and_basis_change(self):
        first=self.configure(terms='<script>fixture</script>\nOriginal terms')['policy'];self.now+=1
        self.configure(False)
        with patch.dict(os.environ,{'CHENGLU_CLAUDE_REFUND_BASIS':'order'}):
            code,result=self.admin.call('/api/admin/claude-coverage')
        self.assertEqual(code,200,result);self.assertEqual(result['configuredBasis'],'order')
        self.assertFalse(result['history'][0]['enabled']);self.assertIsNone(result['history'][0]['policy'])
        self.assertEqual(result['history'][1]['policy'],first)
        self.assertEqual(result['history'][1]['policy']['basis'],'membership')
    def test_admin_projection_is_bounded_and_contains_no_device_evidence(self):
        _,_,d,_,_,row,_=self.enrolled()
        with patch.object(coverage,'stamp',return_value=self.now):code,result=self.admin.call('/api/admin/claude-coverage')
        self.assertEqual(code,200,result);self.assertGreaterEqual(result['activeRegistrations'],1)
        for value in [d['deviceToken'],row['receiptId'],row['id'],'token_hash','sealed_envelope','exitIPv4']:
            self.assertNotIn(value,json.dumps(result))
        with app.connect() as c:
            start=coverage.policy(c)['revision']
            for n in range(55):c.execute('INSERT INTO claude_coverage_policies VALUES(?,?,?,?,?,?)',(start+n+1,str(uuid.uuid4()),0,'{}',self.now,'test_admin'))
        code,result=self.admin.call('/api/admin/claude-coverage');self.assertEqual(code,200,result)
        self.assertEqual(len(result['history']),50);self.assertEqual(result['historyLimit'],50)
        self.assertEqual([r['revision'] for r in result['history']],list(range(start+55,start+5,-1)))
    def test_signed_enrollment_is_device_bound_private_and_idempotent(self):
        o,a,d,_,body,row,result=self.enrolled();value=self.decoded(result)
        self.assertEqual(value['deviceId'],d['deviceId']);self.assertEqual(value['nonce'],body['requestId']);self.assertEqual(value['topic'],'claude-coverage')
        self.assertEqual(row['recordedUntil'],self.now+60000);self.assertEqual(row['evidenceType'],'device-reported');self.assertTrue(row['manualReviewRequired'])
        self.assertEqual(self.call(d,'enroll',body,at=self.now+30000),(200,result))
        self.assertEqual(len(self.order(o)['claude_coverages']),1)
        for secret in (d['deviceToken'],'token_hash','SessionKey','observation',a+'@fixture.test'):self.assertNotIn(secret,json.dumps(value))
        self.assertEqual(self.call(d,'enroll',dict(body,requestId=str(uuid.uuid4())))[0],409)
    def test_native_eligible_accounts_are_signed_owned_and_rechecked(self):
        o,a,d,_,_=self.body();other,other_a,other_d,_=self.fixture()
        code,result=self.call(d,'status',{'nonce':str(uuid.uuid4())});self.assertEqual(code,200,result)
        rows=self.decoded(result)['eligibleAccounts'];self.assertEqual([(r['orderId'],r['accountId']) for r in rows],[(o,a)])
        self.assertNotIn(other_a,json.dumps(rows));self.assertNotIn(d['deviceToken'],json.dumps(rows))
        with app.connect() as c:c.execute("UPDATE account_inventory SET status='disabled' WHERE id=?",(a,))
        self.assertEqual(self.decoded(self.call(d,'status',{'nonce':str(uuid.uuid4())})[1])['eligibleAccounts'],[])
    def test_shared_exit_devices_have_independent_sample_budgets(self):
        _,_,d,_,_=self.body();_,_,other,_=self.fixture()
        with app.connect() as c:
            c.execute('INSERT OR REPLACE INTO rate_limits VALUES(?,?,?)',('client-coverage:'+d['deviceId'],120,int(time.time())+60))
            c.execute('INSERT OR REPLACE INTO rate_limits VALUES(?,?,?)',('client-device:127.0.0.1',120,int(time.time())+60))
        self.assertEqual(self.call(d,'status',{'nonce':str(uuid.uuid4())})[0],429)
        self.assertEqual(self.call(other,'status',{'nonce':str(uuid.uuid4())})[0],200)
        self.assertEqual(self.call({'deviceToken':'invalid'},'status',{'nonce':str(uuid.uuid4())})[0],429)
    def test_ordered_pulses_persist_retry_response_without_extending_twice(self):
        _,_,d,_,body,row,_=self.enrolled();at=self.now+20000;request=self.pulse(body,row,at)
        code,result=self.call(d,'pulse',request,at=at);self.assertEqual(code,200,result);current=self.decoded(result)['coverage'];self.assertEqual(current['recordedUntil'],at+60000)
        self.assertEqual(self.call(d,'pulse',request,at=at+20000),(200,result))
        self.assertEqual(self.call(d,'pulse',dict(request,requestId=str(uuid.uuid4())),at=at+20000)[0],409)
        with app.connect() as c:self.assertEqual(c.execute('SELECT COUNT(*) FROM claude_coverage_samples WHERE coverage_id=?',(row['id'],)).fetchone()[0],2)
        self.assertEqual(self.call(d,'pulse',dict(request,sequence=4),at=at+20000)[0],409)
    def test_too_frequent_pulse_does_not_consume_sequence(self):
        _,_,d,_,body,row,_=self.enrolled();early=self.pulse(body,row,self.now+1000)
        self.assertEqual(self.call(d,'pulse',early,at=self.now+1000)[0],429)
        later=self.pulse(body,row,self.now+20000);self.assertEqual(self.call(d,'pulse',later,at=self.now+20000)[0],200)
    def test_gap_cannot_be_backfilled_or_silently_resumed(self):
        _,_,d,_,body,row,_=self.enrolled();at=self.now+60001
        code,r=self.call(d,'pulse',self.pulse(body,row,at),at=at);self.assertEqual(code,200);value=self.decoded(r)['coverage'];self.assertEqual(value['reason'],'sample-gap');self.assertEqual(value['recordedUntil'],row['recordedUntil'])
        code,r=self.call(d,'pulse',self.pulse(body,row,at+20000,seq=2),at=at+20000);self.assertEqual(code,200);self.assertEqual(self.decoded(r)['coverage']['phase'],'needs-recheck')
    def test_pause_conflict_drift_and_generation_changes_stop_future_windows(self):
        for change in ({'phase':'paused'},{'conflictFree':False},{'exitIPv4':'8.8.8.8'},{'generation':str(uuid.uuid4())},{'sourceDigest':'b'*64},{'claudeReachable':False}):
            with self.subTest(change=change):
                _,_,d,_,body,row,_=self.enrolled();at=self.now+20000
                code,r=self.call(d,'pulse',self.pulse(body,row,at,**change),at=at);self.assertEqual(code,200,r)
                v=self.decoded(r)['coverage'];self.assertEqual(v['phase'],'needs-recheck');self.assertEqual(v['recordedUntil'],row['recordedUntil'])
    def test_explicit_stop_preserves_history_but_does_not_resume(self):
        _,_,d,_,body,row,_=self.enrolled();request={'requestId':str(uuid.uuid4()),'coverageId':row['id'],'sequence':1,'reason':'user-stopped'}
        code,r=self.call(d,'stop',request,at=self.now+1000);self.assertEqual(code,200);self.assertEqual(self.decoded(r)['coverage']['phase'],'stopped')
        self.assertEqual(self.call(d,'stop',request,at=self.now+20000),(200,r))
        code,r=self.call(d,'pulse',self.pulse(body,row,self.now+20000,seq=2),at=self.now+20000);self.assertEqual(code,200);self.assertEqual(self.decoded(r)['coverage']['recordedUntil'],row['recordedUntil'])
    def test_policy_changes_do_not_rewrite_accepted_terms_or_extend_old_registration(self):
        _,_,d,_,body,row,_=self.enrolled();old=row['policy'];self.configure(True,terms='New explicit terms')
        code,r=self.call(d,'pulse',self.pulse(body,row,self.now+20000),at=self.now+20000);self.assertEqual(code,200);v=self.decoded(r)['coverage'];self.assertEqual(v['reason'],'policy-changed');self.assertEqual(v['policy'],old)
    def test_later_policy_changes_cannot_erase_incident_registration_requirement(self):
        o,_,_,claim,_,row,_=self.enrolled();incident=(self.now+5000)//1000
        self.now+=10000;self.configure(False)
        self.assertEqual(self.action(o,'preview_claude_refund',**dict(claim,occurred_at=incident))[0],409)
        self.assertEqual(self.preview(o,dict(claim,occurred_at=incident,coverage_id=row['id']))['coverage_id'],row['id'])
        self.assertTrue(self.action(o,'claude_refund_options',occurred_at=incident)[1]['coverageRequired'])
        disabled_incident=(self.now+2000)//1000
        self.now+=4000;self.configure(True,terms='Replacement fixture policy')
        self.assertFalse(self.action(o,'claude_refund_options',occurred_at=disabled_incident)[1]['coverageRequired'])
    def test_window_is_capped_by_account_expiry_and_expired_account_cannot_extend(self):
        o,a,d,_,body=self.body();end=(self.now//1000+30)*1000
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(end//1000,a))
        code,result=self.call(d,'enroll',body);self.assertEqual(code,200,result);row=self.decoded(result)['coverage'];self.assertEqual(row['recordedUntil'],end)
        at=self.now+20000;code,result=self.call(d,'pulse',self.pulse(body,row,at),at=at);self.assertEqual(code,200,result);self.assertEqual(self.decoded(result)['coverage']['recordedUntil'],end)
        code,result=self.call(d,'pulse',self.pulse(body,row,end+1,seq=2),at=end+1);self.assertEqual(code,200,result);self.assertEqual(self.decoded(result)['coverage']['reason'],'sample-gap')
    def test_rotated_device_token_cannot_resume_previous_binding(self):
        _,_,d,_,body,row,_=self.enrolled();new_token='T'*43
        with app.connect() as c:c.execute('UPDATE client_devices SET token_hash=? WHERE id=?',(app.client_authority.digest(new_token),d['deviceId']))
        replacement=dict(d,deviceToken=new_token)
        self.assertEqual(self.call(replacement,'pulse',self.pulse(body,row,self.now+20000),at=self.now+20000)[0],403)
        code,r=self.call(replacement,'status',{'nonce':str(uuid.uuid4())});self.assertEqual(code,200,r);self.assertEqual(self.decoded(r)['coverages'],[])
    def test_cross_device_order_account_and_origin_are_rejected(self):
        _,_,d,_,body,row,_=self.enrolled();other,account,device,_=self.fixture()
        self.assertEqual(self.call(device,'pulse',self.pulse(body,row,self.now+20000),at=self.now+20000)[0],403)
        for change in ({'orderId':other},{'accountId':account}):self.assertEqual(self.call(d,'enroll',dict(body,requestId=str(uuid.uuid4()),**change))[0],403)
        self.assertEqual(self.call(d,'status',{'nonce':str(uuid.uuid4())},headers={'Origin':'https://outside.invalid'})[0],403)
        self.assertEqual(self.call({'deviceToken':'invalid'},'status',{'nonce':str(uuid.uuid4())})[0],401)
    def test_revoked_banned_or_refunded_identity_cannot_extend(self):
        for mutation in ('revoked','banned','refund'):
            o,_,d,_,body,row,_=self.enrolled()
            with app.connect() as c:
                if mutation=='revoked':c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(d['deviceId'],))
                elif mutation=='banned':c.execute('INSERT OR REPLACE INTO client_customer_status(user_id,banned) SELECT user_id,1 FROM orders WHERE id=?',(o,))
                else:c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(o,))
            self.assertEqual(self.call(d,'pulse',self.pulse(body,row,self.now+20000),at=self.now+20000)[0],403)
            if mutation=='banned':
                with app.connect() as c:c.execute('DELETE FROM client_customer_status')
    def test_unassigned_account_and_refund_component_stop_renewal(self):
        for change in ('account','membership'):
            o,a,d,_,body,row,_=self.enrolled()
            with app.connect() as c:
                if change=='account':c.execute("UPDATE account_inventory SET status='disabled' WHERE id=?",(a,))
                else:c.execute("UPDATE order_components SET state='refunded' WHERE order_id=? AND kind='membership'",(o,))
            code,r=self.call(d,'pulse',self.pulse(body,row,self.now+20000),at=self.now+20000);self.assertEqual(code,200);self.assertEqual(self.decoded(r)['coverage']['reason'],'eligibility-changed')
    def test_invalid_observations_and_enrollment_fields_do_not_grant(self):
        _,_,d,_,body=self.body()
        for change in ({'observedAt':self.now+1},{'observedAt':self.now-30001},{'exitIPv4':'::1'},{'conflictFree':'true'},{'secret':'PRIVATE'},{'sourceDigest':'bad'}):
            value=copy.deepcopy(body);value['observation'].update(change);self.assertEqual(self.call(d,'enroll',value)[0],400)
        for change in ({'accountId':{}},{'receiptId':[]},{'accepted':False}):self.assertIn(self.call(d,'enroll',dict(body,**change))[0],(400,409))
    def test_new_negative_receipt_for_same_ip_cannot_be_hidden_with_another_report_id(self):
        o,_,d,_,body,row,_=self.enrolled();at=self.now+20000
        raw=ipqs_raw();raw['recent_abuse']=True
        with patch('client_authority.time.time',return_value=at/1000),app.connect() as c:
            app.client_authority.device_api(c,d['deviceToken'],'screening-reputation',{'ip':'1.1.1.1','sourceDigest':'a'*64,'reportId':str(uuid.uuid4())},app.DATA,client_reputation.evaluate(raw,'1.1.1.1'))
        code,r=self.call(d,'pulse',self.pulse(body,row,at),at=at);self.assertEqual(code,200,r);self.assertEqual(self.decoded(r)['coverage']['reason'],'eligibility-changed')
    def test_signing_failure_rolls_back_registration_and_sample(self):
        _,_,d,_,body=self.body()
        with patch.object(coverage.authority,'signed',side_effect=app.operations.OpsError('synthetic signing failure',503)):
            self.assertEqual(self.call(d,'enroll',body)[0],503)
        with app.connect() as c:self.assertIsNone(c.execute('SELECT 1 FROM claude_coverages WHERE request_id=?',(body['requestId'],)).fetchone())
        self.assertEqual(self.call(d,'enroll',body)[0],200)
    def test_refund_links_immutable_sample_and_frozen_basis_but_still_needs_human_review(self):
        o,a,d,claim,body,row,_=self.enrolled();claim=dict(claim,occurred_at=(self.now+10000)//1000,coverage_id=row['id'])
        with patch.dict(os.environ,{'CHENGLU_CLAUDE_REFUND_BASIS':'order'}):
            quoted=self.preview(o,claim);self.assertEqual(quoted['basis'],'membership');self.assertEqual(quoted['coverage_evidence']['evidenceType'],'device-reported')
            saved=self.submit(o,claim)
        self.assertEqual(saved['coverage_id'],row['id']);snapshot=json.loads(saved['coverage_evidence']);self.assertEqual(snapshot['policy'],row['policy'])
        self.assertEqual(self.finish(o,saved,coverage_verified=False)[0],409)
        self.retire(o,a);code,result=self.finish(o,saved);self.assertEqual(code,200,result)
        self.assertEqual(result['order']['claude_refund_claims'][0]['coverage_evidence'],saved['coverage_evidence'])
    def test_incident_outside_sample_wrong_account_or_missing_registration_cannot_quote(self):
        o,_,_,claim,_,row,_=self.enrolled()
        for extra in ({'occurred_at':(self.now+10000)//1000},{'occurred_at':(self.now-1000)//1000,'coverage_id':row['id']},{'occurred_at':(self.now+10000)//1000,'coverage_id':str(uuid.uuid4())}):
            self.assertEqual(self.action(o,'preview_claude_refund',**dict(claim,**extra))[0],409)
        code,result=self.action(o,'claude_refund_options',occurred_at=(self.now+10000)//1000);self.assertEqual(code,200);self.assertTrue(result['coverageRequired']);self.assertEqual(result['coverageWindows'][0]['coverageId'],row['id'])
