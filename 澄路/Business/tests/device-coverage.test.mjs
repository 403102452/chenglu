import test from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID,verify} from 'node:crypto';
import {fixture} from '../../Tests/coverage_sandbox_fixture.mjs';
const setup=async t=>{const x=await fixture();t.after(x.cleanup);return x};
const enroll=async x=>x.decode(await x.call('enroll',x.body())).coverage;
const pulse=(x,r,extra={})=>({requestId:randomUUID(),coverageId:r.id,sequence:r.sequence+1,receiptId:r.receiptId,observation:x.observe(),...extra});
test('sandbox device feed is signed, explicitly test-only and contains only owned assigned Claude cards',async t=>{
 const x=await setup(t),e=await x.call('status',{nonce:randomUUID()}),v=x.decode(e);assert(verify(null,Buffer.from(e.payload,'base64'),x.s.keys.publicKey,Buffer.from(e.signature,'base64')));assert.equal(v.mode,'local-sandbox');assert.equal(v.testOnly,true);assert.equal(v.eligibleAccounts.length,1);assert.equal(v.eligibleAccounts[0].accountId,x.account.id);
 for(const secret of [x.device.deviceToken,'synthetic-session-not-a-real-credential','tokenHash','secret'])assert(!JSON.stringify(v).includes(secret));
 x.s.run("UPDATE inventory SET state='quarantine' WHERE id=?",x.account.id);assert.equal(x.decode(await x.call('status',{nonce:randomUUID()})).eligibleAccounts.length,0);
});
test('native enrollment and sequenced retries never get extended by the legacy background monitor',async t=>{
 const x=await setup(t),body=x.body(),first=await x.call('enroll',body),r=x.decode(first).coverage;assert.equal((await x.call('enroll',body)).signature,first.signature);
 await assert.rejects(x.call('enroll',{...body,observation:{...body.observation,conflictFree:false}}),/请求编号/);
 x.advance(20000);await x.c.monitor();assert.equal(x.s.recordByID('claude-coverage',r.id).data.coveredUntil,r.recordedUntil);
 const p=pulse(x,r),next=await x.call('pulse',p);assert(x.decode(next).coverage.recordedUntil>r.recordedUntil);assert.deepEqual(await x.call('pulse',p),next);
 await assert.rejects(x.call('pulse',{...p,requestId:randomUUID()}),/序号/);assert.equal(x.s.records('native-coverage-sample').length,2);
});
test('signed stop keeps original financial interval and existing refund review settles once',async t=>{
 const x=await setup(t),r=await enroll(x);x.advance(1000);
 const stop={requestId:randomUUID(),coverageId:r.id,sequence:1,reason:'paused'},s=x.decode(await x.call('stop',stop)).coverage;assert.equal(s.phase,'stopped');assert.equal(s.recordedUntil,r.recordedUntil);
 const claim=x.c.claim(x.u,{coverageId:r.id,occurredAt:x.now(),reason:'Synthetic ban evidence',requestKey:randomUUID(),confirmTest:true});assert(claim.amount>0);
 assert.throws(()=>x.c.review(x.admin,{id:claim.id,decision:'approve',reason:'Synthetic review',confirmTest:true,evidenceVerified:false}),/核验/);
 const args={id:claim.id,decision:'approve',reason:'Synthetic evidence confirmed',confirmTest:true,evidenceVerified:true};const done=x.c.review(x.admin,args);assert.equal(done.state,'refunded');assert.equal(x.c.review(x.admin,args).refundId,done.refundId);assert.equal(x.s.records('refund').length,1);assert.equal(x.b.ticket(x.u,claim.ticketId).state,'closed');
});
test('client claims cannot bypass independent guard probes or current device/financial ownership',async t=>{
 const x=await setup(t);await assert.rejects(x.call('enroll',{...x.body(),accountId:randomUUID()}),/账号或订单/);
 x.status.phase='paused';await assert.rejects(x.call('enroll',x.body()));assert.equal(x.s.records('native-coverage').length,0);x.status.phase='protected';
 const r=await enroll(x);x.advance(20000);x.status.phase='paused';const next=x.decode(await x.call('pulse',pulse(x,r))).coverage;assert.equal(next.phase,'needs-recheck');assert.equal(next.recordedUntil,r.recordedUntil);
 x.b.unbind(x.u,x.device.deviceId);await assert.rejects(x.call('status',{nonce:randomUUID()}),/凭据无效/);
});
test('gap, changed source, early or malformed samples cannot extend coverage',async t=>{
 const x=await setup(t),r=await enroll(x);await assert.rejects(x.call('pulse',pulse(x,r)),/频繁/);
 await assert.rejects(x.call('pulse',pulse(x,r,{sequence:3})),/顺序/);await assert.rejects(x.call('pulse',{...pulse(x,r),unexpected:true}),/字段/);
 x.advance(61000);const n=x.decode(await x.call('pulse',pulse(x,r))).coverage;assert.equal(n.phase,'needs-recheck');assert.equal(n.recordedUntil,r.recordedUntil);
});
test('failure to sign enrollment rolls back both native and legacy records',async t=>{
 const x=await setup(t),body=x.body(),original=x.s.signed;x.s.signed=()=>{throw Error('synthetic signer failure')};await assert.rejects(x.call('enroll',body),/signer/);x.s.signed=original;
 assert.equal(x.s.records('native-coverage').length,0);assert.equal(x.s.records('claude-coverage').length,0);assert.equal(x.s.records('native-coverage-sample').length,0);assert.equal((await enroll(x)).sequence,0);
});
test('HTTP device endpoint rejects browser origins and revoked or foreign credentials',async t=>{
 const x=await setup(t);await new Promise(r=>x.server.listen(0,'127.0.0.1',r));const origin='http://127.0.0.1:'+x.server.address().port;
 const req=async(token,headers={})=>fetch(origin+'/api/device/coverage/status',{method:'POST',headers:{'content-type':'application/json',authorization:'Bearer '+token,...headers},body:JSON.stringify({nonce:randomUUID()})});
 assert.equal((await req('invalid')).status,401);assert.equal((await req(x.device.deviceToken,{origin})).status,403);assert.equal((await req(x.device.deviceToken,{'sec-fetch-site':'same-origin'})).status,403);const good=await req(x.device.deviceToken);assert.equal(good.status,200);assert.equal(x.decode((await good.json()).data).testOnly,true);
 x.b.unbind(x.u,x.device.deviceId);assert.equal((await req(x.device.deviceToken)).status,401);
});
test('device sampling rate limit is bounded and does not consume a ledger sequence',async t=>{
 const x=await setup(t),r=await enroll(x);x.d.budgets.set(x.device.deviceId,{until:x.now()+60000,count:120});await assert.rejects(x.call('status',{nonce:randomUUID()}),e=>e.status===429);assert.equal(x.d.meta(r.id).data.sequence,0);
 x.advance(60001);assert.equal(x.decode(await x.call('status',{nonce:randomUUID()})).coverages[0].phase,'expired');
});
test('fixture and excluded receipts never enter the native connection-backed coverage pool',async t=>{
 const x=await setup(t),body=x.body(),r=x.s.recordByID('claude-screen',body.receiptId);
 for(const change of [{evidenceMode:'fixture'},{verdict:'excluded'},{provider:'public-feeds'}]){x.s.record('claude-screen',r.id,r.owner,{...r.data,...change});await assert.rejects(x.call('enroll',body),/IPQS/)}
 assert.equal(x.s.records('native-coverage').length,0);
});
test('another valid device cannot inspect or stop an account belonging to the first device',async t=>{
 const x=await setup(t),r=await enroll(x);x.b.accept(x.other,{version:x.b.agreement,accepted:true});const o=x.b.createOrder(x.other,{planId:'bundle',requestKey:'other-native-order'});x.b.sandboxPay(x.other,{orderId:o.id,confirmTest:true});const l=x.s.get('SELECT * FROM licenses WHERE order_id=?',o.id),other=x.b.activate(x.other,{code:x.b.revealCode(x.other,l.id).code,installation:'other-isolated-mac',name:'Other Mac',platform:'macos'});
 const feed=x.decode(await x.d.handle(other.deviceToken,'status',{nonce:randomUUID()}));assert.deepEqual(feed.coverages,[]);assert.deepEqual(feed.eligibleAccounts,[]);
 await assert.rejects(x.d.handle(other.deviceToken,'stop',{requestId:randomUUID(),coverageId:r.id,sequence:1,reason:'user-stopped'}),e=>e.status===403);assert.equal(x.d.meta(r.id).data.sequence,0);
});
