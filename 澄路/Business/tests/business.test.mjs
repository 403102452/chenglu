import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {verify} from 'node:crypto';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
function setup(t){const dir=mkdtempSync(join(tmpdir(),'chenglu-business-test-'));const s=new Store(dir);let now=Date.now();const b=new Business(s,{clock:()=>now});const password='Unit-test-password-42';const u=b.createUser({email:'one@example.test',password}),v=b.createUser({email:'two@example.test',password});const admin=s.get("SELECT * FROM users WHERE role='admin'");b.accept(u,{version:b.agreement,accepted:true});b.accept(v,{version:b.agreement,accepted:true});t.after(()=>{s.close();rmSync(dir,{recursive:true,force:true})});return {b,s,u,v,admin,dir,advance:ms=>{now+=ms},purchase:(user=u,planId='bundle')=>b.createOrder(user,{kind:'purchase',planId,requestKey:crypto.randomUUID()})}}
const pay=(b,u,o)=>b.sandboxPay(u,{orderId:o.id,confirmTest:true});
test('authentication, agreement and role isolation',t=>{const {b,s,u,v}=setup(t);const a=b.login({email:u.email,password:'Unit-test-password-42'});assert.equal(b.auth(a.token).id,u.id);assert.throws(()=>b.adminData(u),/管理员/);b.logout(a.token);assert.throws(()=>b.auth(a.token),/失效/);assert.throws(()=>b.accept(u,{version:b.agreement,accepted:false}),/明确同意/);const fresh=b.createUser({email:'three@example.test',password:'Unit-test-password-43'});assert.throws(()=>b.trial(fresh),/协议/);assert.equal(s.get('SELECT COUNT(*) AS n FROM users').n,4)});
test('signed payment replay never duplicates entitlements',t=>{const {b,s,u,purchase}=setup(t),o=purchase();const event={id:'event-1',orderId:o.id,amount:o.amount,currency:'CNY',status:'paid'},signed=b.signedPayment(event);b.paymentCallback(signed.body,signed.timestamp,signed.signature);assert.equal(b.paymentCallback(signed.body,signed.timestamp,signed.signature).duplicate,true);const other=b.signedPayment({...event,id:'event-2'});b.paymentCallback(other.body,other.timestamp,other.signature);assert.equal(s.get('SELECT COUNT(*) AS n FROM licenses WHERE order_id=?',o.id).n,1)});
test('bad callback signature, amount, stale time and ID collision roll back',t=>{const {b,s,purchase,advance}=setup(t),o=purchase();let x=b.signedPayment({id:'event',orderId:o.id,amount:o.amount+1,currency:'CNY',status:'paid'});assert.throws(()=>b.paymentCallback(x.body,x.timestamp,x.signature),/金额/);assert.equal(s.get('SELECT state FROM orders WHERE id=?',o.id).state,'pending');x=b.signedPayment({id:'event',orderId:o.id,amount:o.amount,currency:'CNY',status:'paid'});assert.throws(()=>b.paymentCallback(x.body,x.timestamp,'0'.repeat(64)),/签名/);advance(301000);assert.throws(()=>b.paymentCallback(x.body,x.timestamp,x.signature),/过期/)});
test('wallet debit, insufficient balance, replay and refund preserve ledger',t=>{const {b,s,u,admin,purchase}=setup(t);const recharge=b.createOrder(u,{kind:'recharge',amount:50000,requestKey:'credit'});pay(b,u,recharge);const o=purchase();b.walletPay(u,{orderId:o.id});b.walletPay(u,{orderId:o.id});assert.equal(b.balance(u.id),30100);const refund=b.requestRefund(u,{orderId:o.id,reason:'测试退款'});b.reviewRefund(admin,{refundId:refund.id,approve:true,reason:'批准测试'});assert.equal(b.balance(u.id),50000);assert.equal(s.get('SELECT state FROM licenses WHERE order_id=?',o.id).state,'revoked');const ledgerBefore=s.all('SELECT * FROM ledger ORDER BY id');const repeated=b.reviewRefund(admin,{refundId:refund.id,approve:true,reason:'重复'});assert.deepEqual(repeated,{state:'approved',amount:19900,creditToWallet:0,testOnly:true});assert.deepEqual(s.all('SELECT * FROM ledger ORDER BY id'),ledgerBefore);assert.throws(()=>b.reviewRefund(admin,{refundId:refund.id,approve:false,reason:'重复改判'}),/已用其他结论处理/);assert.equal(b.balance(u.id),50000);const costly=purchase(u,'annual');assert.throws(()=>b.walletPay(u,{orderId:costly.id}),/不足/);assert.equal(s.get('SELECT state FROM orders WHERE id=?',costly.id).state,'pending')});
test('spent recharge cannot be refunded into negative balance',t=>{const {b,u,admin,purchase}=setup(t);const r=b.createOrder(u,{kind:'recharge',amount:20000,requestKey:'credit'});pay(b,u,r);b.walletPay(u,{orderId:purchase().id});const refund=b.requestRefund(u,{orderId:r.id,reason:'测试'});assert.throws(()=>b.reviewRefund(admin,{refundId:refund.id,approve:true,reason:'测试'}),/余额已使用/);assert.equal(b.balance(u.id),100)});
test('immutable purchase terms survive catalogue edits',t=>{const {b,s,u,admin,purchase}=setup(t);const o=purchase();b.plan(admin,{id:'bundle',name:'修改套餐',price:30000,days:1,tier:2,devices:1,account:false,active:true});pay(b,u,o);const l=s.get('SELECT * FROM licenses WHERE order_id=?',o.id);assert.equal(l.expires-l.starts,30*86400000);assert.equal(s.recordByID('license-terms',l.id+':terms').data.devices,1)});
test('idempotency key cannot be reused for changed order',t=>{const {b,u}=setup(t);const o=b.createOrder(u,{kind:'recharge',amount:1000,requestKey:'one'});assert.equal(b.createOrder(u,{kind:'recharge',amount:1000,requestKey:'one'}).id,o.id);assert.throws(()=>b.createOrder(u,{kind:'recharge',amount:2000,requestKey:'one'}),/不同订单/)});
test('offline approval is privileged and issues once',t=>{const {b,s,u,admin,purchase}=setup(t),o=purchase();b.offlineRequest(u,{orderId:o.id,note:'本机模拟转账'});assert.throws(()=>b.reviewOffline(u,{orderId:o.id,approve:true,reason:'尝试'}),/管理员/);b.reviewOffline(admin,{orderId:o.id,approve:true,reason:'测试核实'});assert.throws(()=>b.reviewOffline(admin,{orderId:o.id,approve:true,reason:'重复'}),/待审核/);assert.equal(s.get('SELECT COUNT(*) AS n FROM licenses WHERE order_id=?',o.id).n,1)});
test('trial limit, device capacity, restore rotation and cross-user denial',t=>{const {b,u,v}=setup(t);const l=b.trial(u);assert.throws(()=>b.trial(u),/一次/);const {code}=b.revealCode(u,l.id);assert.throws(()=>b.revealCode(v,l.id),/无权/);const a=b.activate(u,{code,installation:'mac-one',name:'My Mac',platform:'macos'});assert.throws(()=>b.activate(u,{code,installation:'mac-two',name:'Other Mac',platform:'macos'}),/另一台电脑/);const restored=b.activate(u,{code,installation:'mac-one',name:'My Mac',platform:'macos'});assert.throws(()=>b.deviceAuth(a.deviceToken),/无效/);assert.equal(b.deviceAuth(restored.deviceToken).device.id,a.deviceId);assert.throws(()=>b.unbind(v,a.deviceId),/无权/);b.unbind(u,a.deviceId);assert.throws(()=>b.deviceAuth(restored.deviceToken),/无效/)});
test('expiry denies config and signed payload detects tampering',t=>{const {b,s,u,advance}=setup(t),l=b.trial(u);const a=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'mac',name:'Mac',platform:'macos'});b.saveExit(u,{name:'Local fixture',provider:{proxies:[{name:'fixture',type:'socks5',server:'127.0.0.1',port:12345}]},testOnly:true});const c=b.config(a.deviceToken);assert(verify(null,Buffer.from(c.payload,'base64'),s.keys.publicKey,Buffer.from(c.signature,'base64')));const tampered=Buffer.from(c.payload,'base64');tampered[10]^=1;assert(!verify(null,tampered,s.keys.publicKey,Buffer.from(c.signature,'base64')));const payload=JSON.parse(Buffer.from(c.payload,'base64'));assert.equal(payload.deviceId,a.deviceId);assert.equal(payload.policy.ipv6,'block');assert.equal(payload.exits.length,1);advance(8*86400000);assert.throws(()=>b.config(a.deviceToken),/到期/)});
test('account delivery, reveal audit, replacement and refund quarantine',t=>{const {b,s,u,v,admin,purchase}=setup(t);const stock=b.inventory(admin,{label:'测试A',username:'test-user',password:'test-password',testOnly:true});const o=purchase();pay(b,u,o);assert.equal(b.accounts(u)[0].id,stock.id);assert.throws(()=>b.revealAccount(v,stock.id),/无权/);assert.equal(b.revealAccount(u,stock.id).testOnly,true);assert(s.get("SELECT id FROM audit WHERE action='account.reveal' AND target=?",stock.id));const next=b.inventory(admin,{label:'测试B',username:'test-user-b',password:'test-password-b',testOnly:true});b.replaceAccount(admin,{accountId:stock.id,inventoryId:next.id,reason:'测试换号'});assert.equal(b.accounts(u)[0].id,next.id);assert.equal(s.get('SELECT state FROM inventory WHERE id=?',stock.id).state,'quarantine');const r=b.requestRefund(u,{orderId:o.id,reason:'测试'});b.reviewRefund(admin,{refundId:r.id,approve:true,reason:'测试'});assert.throws(()=>b.revealAccount(u,next.id));assert.equal(s.get('SELECT state FROM inventory WHERE id=?',next.id).state,'quarantine')});
test('ticket attachment redaction, reply notification, close/reopen, ownership',t=>{const {b,u,v,admin}=setup(t);const a=b.attachment(u,{name:'diagnosis.txt',mime:'text/plain',base64:Buffer.from('token: abcdef\nproxy https://example.test/?secret=abc\nip 1.2.3.4').toString('base64')});const decoded=Buffer.from(b.getAttachment(u,a.id).base64,'base64').toString();assert(!decoded.includes('abcdef'));assert(!decoded.includes('1.2.3.4'));const ticket=b.createTicket(u,{category:'担心真实IP暴露',title:'检查请求',body:'请检查测试报告',attachments:[a.id]});assert.throws(()=>b.ticket(v,ticket.id),/无权/);b.replyTicket(admin,ticket.id,{body:'已收到测试报告'});assert(b.messages(u).some(m=>m.title==='工单收到回复'));b.ticketState(u,ticket.id,{state:'closed',rating:5});assert.throws(()=>b.replyTicket(u,ticket.id,{body:'关闭后回复'}),/已关闭/);b.ticketState(u,ticket.id,{state:'open'});assert.equal(b.ticket(u,ticket.id).state,'open')});
test('recharge and purchase data survive database restart without duplicate bootstrap',t=>{const {b,s,u,dir}=setup(t);const r=b.createOrder(u,{kind:'recharge',amount:1000,requestKey:'credit'});pay(b,u,r);const second=new Store(dir);const reopened=new Business(second);assert.equal(reopened.balance(u.id),1000);assert.equal(second.get("SELECT COUNT(*) AS n FROM users WHERE role='admin'").n,1);second.close();assert(!readFileSync(join(dir,'secrets.json'),'utf8').includes('Unit-test-password'))});
test('user suspension invalidates existing login and device credentials',t=>{const {b,u,admin}=setup(t);const login=b.login({email:u.email,password:'Unit-test-password-42'});const l=b.trial(u),a=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'one',name:'Mac',platform:'macos'});b.setUser(admin,{userId:u.id,disabled:true});assert.throws(()=>b.auth(login.token),/失效/);assert.throws(()=>b.deviceAuth(a.deviceToken),/无效/);b.setUser(admin,{userId:u.id,disabled:false});assert.throws(()=>b.auth(login.token),/失效/)});
test('browser probe nonce, single submission, expiration and device ownership',t=>{const {b,u,v,advance}=setup(t);const l=b.trial(u),a=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'browser',name:'Mac',platform:'macos'});const other=b.trial(v),d=b.activate(v,{code:b.revealCode(v,other.id).code,installation:'browser2',name:'Other',platform:'macos'});const probe=b.browserTest(a.deviceToken,{expectedIPv4:'203.0.113.1'});assert.throws(()=>b.browserResult({id:probe.id,nonce:'bad',result:{}}),/凭据/);assert.throws(()=>b.getBrowserTest(d.deviceToken,{id:probe.id}),/不属于/);b.browserResult({id:probe.id,nonce:probe.nonce,result:{ipv4:'203.0.113.1',ipv6:'',candidates:[],errors:['IPv6查询未完成'],userAgent:'Test browser'}});const reply=b.getBrowserTest(a.deviceToken,{id:probe.id});assert.equal(reply.state,'complete');assert.equal(reply.result.candidates.length,0);assert.equal(reply.nonceHash,undefined);assert.throws(()=>b.browserResult({id:probe.id,nonce:probe.nonce,result:{}}),/已经提交/);const expired=b.browserTest(a.deviceToken,{});advance(601000);assert.throws(()=>b.browserResult({id:expired.id,nonce:expired.nonce,result:{}}),/过期/)});

test('renewal continues the same device token and account without consuming stock twice',t=>{
  const {b,s,u,admin,purchase,advance}=setup(t);
  const stock=b.inventory(admin,{label:'续费测试',username:'renewal-user',password:'renewal-password',testOnly:true});
  const first=purchase();pay(b,u,first);const l=s.get('SELECT * FROM licenses WHERE order_id=?',first.id);
  const d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'renewal-mac',name:'Mac',platform:'macos'});
  const next=purchase();pay(b,u,next);const renewal=s.get('SELECT * FROM licenses WHERE order_id=?',next.id);
  assert.equal(renewal.starts,l.expires);assert.equal(b.deviceAuth(d.deviceToken).license.id,l.id);
  advance(30*86400000+1);assert.equal(b.deviceAuth(d.deviceToken).license.id,renewal.id);
  assert.equal(b.accounts(u)[0].id,stock.id);assert.equal(b.accounts(u)[0].license_id,renewal.id);
  assert.equal(b.revealAccount(u,stock.id).username,'renewal-user');
  const before=s.get("SELECT COUNT(*) AS n FROM audit WHERE action='device.renew'").n;b.me(u);b.config(d.deviceToken);
  assert.equal(s.get("SELECT COUNT(*) AS n FROM audit WHERE action='device.renew'").n,before);
  const refund=b.requestRefund(u,{orderId:next.id,reason:'续费退款测试'});b.reviewRefund(admin,{refundId:refund.id,approve:true,reason:'测试核实'});
  assert.throws(()=>b.deviceAuth(d.deviceToken),/无效/);assert.throws(()=>b.revealAccount(u,stock.id));
});
test('refunded future renewal does not revoke the current device and cannot resurrect after expiry',t=>{
  const {b,s,u,admin,purchase,advance}=setup(t),first=purchase();pay(b,u,first);const l=s.get('SELECT * FROM licenses WHERE order_id=?',first.id);
  const d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'current',name:'Mac',platform:'macos'});
  const next=purchase();pay(b,u,next);const refund=b.requestRefund(u,{orderId:next.id,reason:'未开始的续费退款'});b.reviewRefund(admin,{refundId:refund.id,approve:true,reason:'测试'});
  assert.equal(b.deviceAuth(d.deviceToken).license.id,l.id);advance(31*86400000);assert.throws(()=>b.deviceAuth(d.deviceToken),/到期/);
});

test('diagnostic attachments remove bearer credentials, nested secrets and IPv6',t=>{
  const {b,u}=setup(t);
  for(const input of ['Authorization: Bearer live-token-value\nIPv6: 2001:db8::1234\nDate: 22:10:03',JSON.stringify({nested:{accessToken:'live-token-value',ip:'2001:db8::1234',url:'https://example.test/?key=123'}})]){
    const a=b.attachment(u,{name:'probe.txt',mime:'text/plain',base64:Buffer.from(input).toString('base64')});
    const clean=Buffer.from(b.getAttachment(u,a.id).base64,'base64').toString();
    assert(!clean.includes('live-token-value'));assert(!clean.includes('2001:db8::1234'));assert(!clean.includes('?key=123'));
  }
});

test('usage is monotonic and idempotent, quota is frozen, UTC month restores configuration',t=>{
  const {b,s,u,admin,purchase,advance}=setup(t);
  b.plan(admin,{id:'personal',name:'1GB测试套餐',price:9900,days:0,tier:1,devices:1,account:false,active:true,trafficLimitGB:1});
  const o=purchase(u,'personal');pay(b,u,o);const l=s.get('SELECT * FROM licenses WHERE order_id=?',o.id),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'meter',name:'Mac',platform:'macos'});
  const first={sessionId:'meter-session-1',upload:100,download:200};b.reportUsage(d.deviceToken,first);b.reportUsage(d.deviceToken,first);
  assert.equal(b.usage(u).download,200);assert.equal(b.reportUsage(d.deviceToken,{...first,download:199}).ignored,true);
  assert.throws(()=>b.reportUsage(d.deviceToken,{...first,upload:-1}),/字节/);
  b.plan(admin,{id:'personal',name:'现售不限流量',price:9900,days:0,tier:1,devices:1,account:false,active:true,trafficLimitGB:0});
  b.reportUsage(d.deviceToken,{...first,download:1000000000});assert.throws(()=>b.config(d.deviceToken),/额度/);
  advance(32*86400000);assert.equal(b.usage(u).download,0);assert(b.config(d.deviceToken).signature);
  b.reportUsage(d.deviceToken,{...first,download:1000000100});assert.equal(b.usage(u).download,100);
  const second={sessionId:'meter-session-2',upload:10,download:20};b.reportUsage(d.deviceToken,second);assert.equal(b.usage(u).download,120);
});

test('order retry preserves original terms after catalogue changes and cancellation clears offline queue',t=>{
  const {b,s,u,admin}=setup(t);const o=b.createOrder(u,{kind:'purchase',planId:'bundle',requestKey:'stable-request'});
  b.plan(admin,{id:'bundle',name:'停售套餐',price:50000,days:1,tier:2,devices:1,account:false,active:false});
  assert.equal(b.createOrder(u,{kind:'purchase',planId:'bundle',requestKey:'stable-request'}).id,o.id);
  assert.equal(b.createOrder(u,{kind:'purchase',planId:'bundle',requestKey:'stable-request'}).amount,19900);
  b.offlineRequest(u,{orderId:o.id,note:'本机线下流程测试'});b.cancelOrder(u,o.id);
  assert.equal(b.adminData(admin).offline.find(r=>r.id===o.id).state,'cancelled');
  assert.throws(()=>b.reviewOffline(admin,{orderId:o.id,approve:true,reason:'重复审核'}),/待审核/);
});

test('device line feedback creates one owned ticket and supports the reply lifecycle',t=>{
  const {b,s,u,v,admin}=setup(t),l=b.trial(u),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'feedback-mac',name:'Mac',platform:'macos'});
  const input={requestId:crypto.randomUUID(),sampleCount:2,switched:false};
  const first=b.lineFeedback(d.deviceToken,input),retry=b.lineFeedback(d.deviceToken,input);
  assert.equal(first.ticketId,retry.ticketId);assert.equal(retry.duplicate,true);assert.equal(s.records('ticket',u.id).length,1);
  assert.throws(()=>b.lineFeedback(d.deviceToken,{...input,switched:true}),/其他内容/);
  assert.throws(()=>b.ticket(v,first.ticketId),/无权/);
  b.replyTicket(admin,first.ticketId,{body:'已检查本机测试线路，请重新测试。'});
  assert.equal(b.ticket(u,first.ticketId).state,'answered');b.ticketState(u,first.ticketId,{state:'closed',rating:5});
  assert.equal(b.ticket(u,first.ticketId).rating,5);assert.equal(b.adminData(admin).tickets.find(x=>x.id===first.ticketId).state,'closed');
  b.unbind(u,d.deviceId);assert.throws(()=>b.lineFeedback(d.deviceToken,{...input,requestId:crypto.randomUUID()}),/无效/);
});
test('line feedback cannot reference another owner, exceed bounds or spam duplicate tickets',t=>{
  const {b,s,u,v,advance}=setup(t),l=b.trial(u),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'feedback-limits',name:'Mac',platform:'macos'});
  const other=b.saveExit(v,{name:'他人出口',provider:{proxies:[{name:'test',type:'socks5',server:'127.0.0.1',port:1234}]}});
  const input={requestId:crypto.randomUUID(),sampleCount:2,switched:true};
  assert.throws(()=>b.lineFeedback(d.deviceToken,{...input,exitId:other.id}),/无权/);
  for(const bad of [{sampleCount:-1},{sampleCount:10001},{switched:'yes'},{requestId:'../x'}])assert.throws(()=>b.lineFeedback(d.deviceToken,{...input,...bad}));
  for(let i=0;i<5;i++)b.lineFeedback(d.deviceToken,{...input,requestId:crypto.randomUUID()});
  assert.throws(()=>b.lineFeedback(d.deviceToken,input),/频繁/);assert.equal(s.records('ticket',u.id).length,5);
  advance(3600001);assert(b.lineFeedback(d.deviceToken,input).ticketId);
});
