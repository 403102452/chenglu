import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {createServer} from '../src/server.mjs';
const day=86400000,password='Local-commerce-fixture-42';
function setup(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-commerce-')),s=new Store(folder);let now=Date.UTC(2026,0,1);const b=new Business(s,{clock:()=>now}),admin=s.get("SELECT * FROM users WHERE role='admin'");t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});
 const user=email=>{const u=b.createUser({email,password});b.accept(u,{version:b.agreement,accepted:true});return u},u=user('payer@example.test'),v=user('other@example.test');
 function buy(plan='bundle',who=u){const order=b.createOrder(who,{planId:plan,requestKey:'purchase-'+Math.random()});b.sandboxPay(who,{orderId:order.id,confirmTest:true});return {order,l:s.get('SELECT * FROM licenses WHERE order_id=?',order.id)}}
 return {folder,s,b,c:b.commerce,admin,u,v,buy,advance:ms=>now+=ms,clock:()=>now};
}
function bind(x,l){return x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'commerce-mac',name:'Fixture Mac',platform:'macos'})}
function upgrade(x,l,target='annual',key='upgrade-request'){const q=x.c.upgradeQuote(x.u,{sourceLicenseId:l.id,planId:target});const o=x.c.createUpgrade(x.u,{quoteId:q.id,requestKey:key,confirmTest:true});return {q,o}}
function pay(x,o){return x.b.sandboxPay(x.u,{orderId:o.id,confirmTest:true})}
test('server quotes remaining-day upgrade credit using integer cents, and freezes the target purchase terms',t=>{
 const x=setup(t),{l}=x.buy();x.advance(10*day);const {q,o}=upgrade(x,l);assert.equal(q.credit,13266);assert.equal(q.amount,86634);assert.equal(q.remainingDays,20);assert.equal(o.amount,q.amount);
 x.s.run('UPDATE plans SET price=999999,devices=1 WHERE id=?','annual');pay(x,o);const next=x.s.get('SELECT * FROM licenses WHERE order_id=?',o.id);assert.equal(next.expires-next.starts,365*day);assert.equal(x.s.recordByID('license-terms',next.id+':terms').data.devices,1);assert.equal(x.s.get('SELECT state FROM licenses WHERE id=?',l.id).state,'superseded');
});
test('successful upgrade migrates the same device credential, assigned account and exit without consuming another stock item',t=>{
 const x=setup(t),account=x.b.inventory(x.admin,{label:'A',username:'fixture-a',password:'fixture-secret-a',testOnly:true}),{l}=x.buy(),d=bind(x,l);x.b.inventory(x.admin,{label:'B',username:'fixture-b',password:'fixture-secret-b',testOnly:true});
 const stock=x.b.managedExits.save(x.admin,{name:'fixture',expectedIPv4:'203.0.113.8',testOnly:true,provider:{proxies:[{name:'one',type:'socks5',server:'127.0.0.1',port:29666,username:'fixture',password:'fixture-only'}]}}),allocation=x.b.managedExits.assign(x.admin,{stockId:stock.id,generation:stock.generation,licenseId:l.id});
 const {o}=upgrade(x,l);pay(x,o);const next=x.b.deviceAuth(d.deviceToken).license;assert.equal(next.order_id,o.id);assert.equal(x.b.accounts(x.u)[0].id,account.id);assert.equal(x.b.accounts(x.u)[0].license_id,next.id);assert.equal(x.s.get("SELECT COUNT(*) AS n FROM inventory WHERE state='available'").n,1);assert.equal(x.b.managedExits.stock(stock.id).data.assignmentId,allocation.assignmentId);assert.equal(x.b.managedExits.stock(stock.id).data.licenseId,next.id);
});
test('upgrade transfers monthly usage once and keeps cumulative meter cursor monotonic',t=>{
 const x=setup(t),{l}=x.buy(),d=bind(x,l);x.b.reportUsage(d.deviceToken,{sessionId:'fixture-meter',upload:100,download:200});const {o}=upgrade(x,l);pay(x,o);
 assert.equal(x.b.usage(x.u).upload,100);assert.equal(x.b.usage(x.u).download,200);x.b.reportUsage(d.deviceToken,{sessionId:'fixture-meter',upload:120,download:250});assert.equal(x.b.usage(x.u).upload,120);assert.equal(x.b.usage(x.u).download,250);
});
test('quote ownership, consent, idempotency and competing upgrade orders are enforced',t=>{
 const x=setup(t),{l}=x.buy(),q=x.c.upgradeQuote(x.u,{sourceLicenseId:l.id,planId:'annual'});
 assert.throws(()=>x.c.upgradeQuote(x.v,{sourceLicenseId:l.id,planId:'annual'}),/无权/);assert.throws(()=>x.c.createUpgrade(x.v,{quoteId:q.id,requestKey:'other',confirmTest:true}),/无权/);assert.throws(()=>x.c.createUpgrade(x.u,{quoteId:q.id,requestKey:'missing-consent'}),/确认/);
 const input={quoteId:q.id,requestKey:'same-request',confirmTest:true},o=x.c.createUpgrade(x.u,input);assert.equal(x.c.createUpgrade(x.u,input).id,o.id);assert.throws(()=>x.c.createUpgrade(x.u,{...input,requestKey:'second-request'}),/已有/);
 assert.throws(()=>x.b.createOrder(x.u,{planId:'bundle',requestKey:'blocked-renewal'}),/升级订单/);assert.throws(()=>x.c.refundQuote(x.u,{orderId:l.order_id}),/取消/);x.b.offlineRequest(x.u,{orderId:o.id,note:'fixture offline'});x.b.cancelOrder(x.u,o.id);assert.equal(x.s.recordByID('offline',o.id).data.state,'cancelled');assert(x.c.refundQuote(x.u,{orderId:l.order_id}).canRequest);
});
test('expired quote and payment reject without charging a wallet or changing old entitlement',t=>{
 const x=setup(t),{l}=x.buy(),q=x.c.upgradeQuote(x.u,{sourceLicenseId:l.id,planId:'annual'});x.advance(300001);assert.throws(()=>x.c.createUpgrade(x.u,{quoteId:q.id,requestKey:'expired',confirmTest:true}),/过期/);
 const recharge=x.b.createOrder(x.u,{kind:'recharge',amount:200000,requestKey:'fund'});pay(x,recharge);const {o}=upgrade(x,l);x.advance(300001);const before=x.b.balance(x.u.id);assert.throws(()=>x.b.walletPay(x.u,{orderId:o.id}),/过期/);assert.equal(x.b.balance(x.u.id),before);assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',o.id).state,'pending');assert.equal(x.s.get('SELECT state FROM licenses WHERE id=?',l.id).state,'active');
});
test('replayed callbacks and wallet retries cannot issue a second upgraded license or migrate twice',t=>{
 const x=setup(t),{l}=x.buy(),recharge=x.b.createOrder(x.u,{kind:'recharge',amount:200000,requestKey:'fund'});pay(x,recharge);const {o}=upgrade(x,l);x.b.walletPay(x.u,{orderId:o.id});const before=x.b.balance(x.u.id);assert.equal(x.b.walletPay(x.u,{orderId:o.id}).duplicate,true);pay(x,o);pay(x,o);assert.equal(x.b.balance(x.u.id),before);assert.equal(x.s.get('SELECT COUNT(*) AS n FROM licenses WHERE order_id=?',o.id).n,1);assert.equal(x.s.all("SELECT * FROM audit WHERE action='upgrade.settle'").length,1);
});
test('refunded source, pending refund, future renewal and capability downgrade prevent upgrade',t=>{
 for(const mutation of ['pending-refund','refund','renewal','capability']){
  const x=setup(t),{l,order}=x.buy();
  if(mutation.includes('refund')){const r=x.b.requestRefund(x.u,{orderId:order.id,reason:'fixture'});if(mutation==='refund')x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'})}
  if(mutation==='renewal')x.buy();if(mutation==='capability')x.s.run("UPDATE plans SET devices=0 WHERE id='annual'");
  assert.throws(()=>x.c.upgradeQuote(x.u,{sourceLicenseId:l.id,planId:'annual'}),undefined,mutation);
 }
});
test('long-term software entitlement is retained with no credit when moving to a timed suite',t=>{
 const x=setup(t),{l}=x.buy('personal'),d=bind(x,l),{q,o}=upgrade(x,l,'bundle');assert.equal(q.credit,0);assert.equal(q.preserveSource,true);pay(x,o);assert.equal(x.s.get('SELECT state FROM licenses WHERE id=?',l.id).state,'active');assert.equal(x.b.deviceAuth(d.deviceToken).license.plan_id,'bundle');x.advance(31*day);assert.throws(()=>x.b.deviceAuth(d.deviceToken));assert(x.b.licenseActive(x.s.get('SELECT * FROM licenses WHERE id=?',l.id)));assert(bind(x,l).deviceToken);
});
test('refund quote is prorated, cross-user protected and frozen-policy based despite plan edits',t=>{
 const x=setup(t),{order}=x.buy();x.advance(10*day);const q=x.c.refundQuote(x.u,{orderId:order.id});assert.equal(q.cashAmount,13266);assert.equal(q.remainingDays,20);assert.throws(()=>x.c.refundQuote(x.v,{orderId:order.id}),/无权/);x.s.run("UPDATE plans SET price=100 WHERE id='bundle'");assert.equal(x.c.refundQuote(x.u,{orderId:order.id}).cashAmount,13266);
});
test('refund approval recomputes remaining value downward, refunds wallet correctly and revokes entitlements',t=>{
 const x=setup(t),recharge=x.b.createOrder(x.u,{kind:'recharge',amount:50000,requestKey:'fund'});pay(x,recharge);const order=x.b.createOrder(x.u,{planId:'bundle',requestKey:'wallet-plan'});x.b.walletPay(x.u,{orderId:order.id});x.advance(10*day);const r=x.b.requestRefund(x.u,{orderId:order.id,reason:'fixture'});assert.equal(r.amount,13266);assert.equal(x.b.requestRefund(x.u,{orderId:order.id,reason:'retry'}).id,r.id);x.advance(day);
 const result=x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'});assert.equal(result.amount,12603);assert.equal(x.b.balance(x.u.id),30100+12603);assert.equal(x.s.get('SELECT state FROM licenses WHERE order_id=?',order.id).state,'revoked');assert.deepEqual(x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'retry'}),result);
});
test('upgraded-order refund separates cash from consumed credit and cannot refund the original twice',t=>{
 const x=setup(t),{l,order}=x.buy();x.advance(10*day);const {q,o}=upgrade(x,l);pay(x,o);assert.throws(()=>x.c.refundQuote(x.u,{orderId:order.id}),/折抵/);
 const quote=x.c.refundQuote(x.u,{orderId:o.id});assert.equal(quote.cashAmount,q.amount);assert.equal(quote.creditToWallet,q.credit);const r=x.b.requestRefund(x.u,{orderId:o.id,reason:'fixture'}),result=x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'});assert.equal(result.creditToWallet,13266);assert.equal(x.b.balance(x.u.id),13266);assert.equal(x.s.get('SELECT state FROM licenses WHERE id=?',l.id).state,'superseded');
});
test('legacy orders without a refund policy keep their original full-refund behavior',t=>{
 const x=setup(t),{order}=x.buy(),terms=x.s.recordByID('order-terms',order.id+':terms');delete terms.data.refundPolicy;x.s.record('order-terms',terms.id,x.u.id,terms.data);x.advance(10*day);assert.equal(x.c.refundQuote(x.u,{orderId:order.id}).policy,'legacy-full');assert.equal(x.c.refundQuote(x.u,{orderId:order.id}).cashAmount,19900);
});
test('trial, zero-credit-balance target and exhausted term cannot manufacture paid upgrade or refunds',t=>{
 const x=setup(t),trial=x.b.trial(x.v);assert.throws(()=>x.c.upgradeQuote(x.v,{sourceLicenseId:trial.id,planId:'annual'}));const {l,order}=x.buy();x.s.run("UPDATE plans SET price=100 WHERE id='annual'");assert.throws(()=>x.c.upgradeQuote(x.u,{sourceLicenseId:l.id,planId:'annual'}),/抵扣价值/);x.advance(31*day);assert.equal(x.c.refundQuote(x.u,{orderId:order.id}).canRequest,false);assert.throws(()=>x.b.requestRefund(x.u,{orderId:order.id,reason:'expired'}),/剩余/);
});
test('upgrade state survives restart and rejected refund leaves the upgraded resources intact',t=>{
 const x=setup(t),{l}=x.buy(),d=bind(x,l),{o}=upgrade(x,l);pay(x,o);const s=new Store(x.folder);
 try{const b=new Business(s,{clock:x.clock});assert.equal(b.deviceAuth(d.deviceToken).license.order_id,o.id);const r=b.requestRefund(x.u,{orderId:o.id,reason:'fixture'});b.reviewRefund(x.admin,{refundId:r.id,approve:false,reason:'test rejection'});assert.equal(b.deviceAuth(d.deviceToken).license.order_id,o.id);assert.equal(b.balance(x.u.id),0)}finally{s.close()}
});
test('HTTP quotes and upgrade creation require owner, explicit test consent and same-origin requests',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-commerce-http-')),app=createServer({folder,port:0}),b=app.business,u=b.createUser({email:'http@example.test',password});b.accept(u,{version:b.agreement,accepted:true});const order=b.createOrder(u,{planId:'bundle',requestKey:'http-purchase'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});const l=app.store.get('SELECT * FROM licenses WHERE order_id=?',order.id),token=b.login({email:u.email,password}).token;
 await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve)});t.after(async()=>{await new Promise(resolve=>app.server.close(resolve));app.store.close();rmSync(folder,{recursive:true,force:true})});const base='http://127.0.0.1:'+app.server.address().port;
 async function call(path,body,extra={}){const r=await fetch(base+'/api'+path,{method:'POST',headers:{Authorization:'Bearer '+token,'Content-Type':'application/json',...extra},body:JSON.stringify(body)});return {status:r.status,value:await r.json()}}
 const q=(await call('/orders/upgrade-quote',{sourceLicenseId:l.id,planId:'annual'})).value.data;assert.equal((await call('/orders/upgrade',{quoteId:q.id,requestKey:'http-upgrade'})).status,400);assert.equal((await call('/orders/upgrade',{quoteId:q.id,requestKey:'http-upgrade',confirmTest:true},{Origin:'https://other.example'})).status,403);
 const upgraded=(await call('/orders/upgrade',{quoteId:q.id,requestKey:'http-upgrade',confirmTest:true})).value.data;assert.equal(upgraded.kind,'upgrade');b.sandboxPay(u,{orderId:upgraded.id,confirmTest:true});assert.equal((await call('/orders/refund-quote',{orderId:upgraded.id})).value.data.cashAmount,upgraded.amount);
});

test('admin refund preview requires admin and preserves purchase policy after plan policy edits',t=>{
 const x=setup(t),{order}=x.buy(),terms=x.b.planTerms(x.s.get("SELECT * FROM plans WHERE id='bundle'"));
 assert.throws(()=>x.b.plan(x.admin,{...terms,refundPolicy:'unrecognized'}),/退款规则/);
 x.b.plan(x.admin,{...terms,refundPolicy:'full'});x.advance(10*day);
 assert.equal(x.c.refundQuote(x.u,{orderId:order.id}).cashAmount,13266);
 const r=x.b.requestRefund(x.u,{orderId:order.id,reason:'fixture'});
 assert.throws(()=>x.c.adminRefundQuote(x.u,{refundId:r.id}));x.advance(day);
 assert.equal(x.c.adminRefundQuote(x.admin,{refundId:r.id}).cashAmount,12603);
 const {order:next}=x.buy();assert.equal(x.c.refundQuote(x.u,{orderId:next.id}).policy,'full');
});

test('offline upgrade approval preserves separate quote and review records and remains refundable',t=>{
 const x=setup(t),{l}=x.buy(),{q,o}=upgrade(x,l);
 x.b.offlineRequest(x.u,{orderId:o.id,note:'local transfer fixture'});
 assert.equal(x.c.pendingUpgrades(x.u.id).length,1);
 x.b.reviewOffline(x.admin,{orderId:o.id,approve:true,reason:'fixture approval'});
 assert.equal(x.s.recordByID('offline',o.id).data.state,'approved');
 assert.equal(x.s.recordByID('upgrade-order',o.id+':upgrade').data.credit,q.credit);
 assert.equal(x.c.refundQuote(x.u,{orderId:o.id}).creditToWallet,q.credit);
 assert.equal(x.c.pendingUpgrades(x.u.id).length,0);
});

test('paid upgrades never auto assign Claude email/session inventory',t=>{
 const x=setup(t),stock=x.b.inventory(x.admin,{kind:'claude-session',label:'Claude operator pool',email:'fixture@example.test',sessionKey:'fixture-session-key-only-42',testOnly:true}),{l}=x.buy('personal'),{o}=upgrade(x,l,'bundle');pay(x,o);
 assert.equal(x.s.get('SELECT state FROM inventory WHERE id=?',stock.id).state,'available');assert.equal(x.b.accounts(x.u).length,0);
});
