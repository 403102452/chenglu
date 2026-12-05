import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {createServer} from '../src/server.mjs';
const password='Local-after-sales-password-42';
function seed(s,b){
  const u=b.createUser({email:'after@example.test',password}),v=b.createUser({email:'other@example.test',password}),admin=s.get("SELECT * FROM users WHERE role='admin'");
  b.accept(u,{version:b.agreement,accepted:true});b.accept(v,{version:b.agreement,accepted:true});
  const stock=b.inventory(admin,{label:'售后测试库存',username:'account-private-name',password:'account-private-password',testOnly:true});
  const order=b.createOrder(u,{planId:'bundle',requestKey:'after-sales-fixture'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});
  const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),a=b.afterSales;
  const input={accountId:stock.id,reason:'测试账号无法登录',requestKey:'report-request-one',confirmTest:true};
  const next=()=>b.inventory(admin,{label:'替换测试库存',username:'replacement-name',password:'replacement-password',testOnly:true});
  const review=(id,decision,extra={})=>a.review(admin,{id,decision,reason:'测试处理说明',confirmTest:true,...extra});
  return {u,v,admin,stock,order,license,a,input,next,review};
}
function setup(t){const dir=mkdtempSync(join(tmpdir(),'chenglu-after-sales-')),s=new Store(dir);let now=Date.now();const b=new Business(s,{clock:()=>now});t.after(()=>{s.close();rmSync(dir,{recursive:true,force:true})});return {dir,s,b,...seed(s,b),advance:ms=>now+=ms,clock:()=>now}}

test('after-sales remains awaiting revocation with open ticket until manual third-party proof, then settles once',t=>{
 const x=setup(t),stock=x.b.managedExits.save(x.admin,{testOnly:true,name:'第三方测试线路',expectedIPv4:'203.0.113.8',provider:{proxies:[{name:'third-party',type:'http',server:'127.0.0.1',port:30000,username:'fixture-user',password:'fixture-only-credential'}]}}),assigned=x.b.managedExits.assign(x.admin,{stockId:stock.id,generation:stock.generation,licenseId:x.license.id});
 const r=x.a.create(x.u,x.input),waiting=x.review(r.id,'refund');assert.equal(waiting.state,'revoking');assert.notEqual(x.b.ticket(x.u,r.ticketId).state,'closed');assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',x.order.id).state,'paid');assert.equal(x.review(r.id,'refund').refundId,waiting.refundId);assert.throws(()=>x.review(r.id,'reject'),/其他方式/);
 x.advance(3*86400000);x.b.commerce.confirmRefundRevocation(x.admin,{refundId:waiting.refundId,resourceId:assigned.assignmentId,confirmTest:true,evidence:'TEST supplier confirms revoked original credentials and terminated existing connections'});
 const done=x.review(r.id,'refund');assert.equal(done.state,'refunded');assert.equal(done.amount,waiting.amount);assert.equal(x.b.ticket(x.u,r.ticketId).state,'closed');assert.equal(x.s.all("SELECT * FROM audit WHERE action='after-sales.resolve' AND target=?",r.id).length,1);
});

test('report is tied to the delivered account, entitlement, order and one private ticket',t=>{
  const x=setup(t),r=x.a.create(x.u,x.input);assert.equal(r.accountId,x.stock.id);assert.equal(r.licenseId,x.license.id);assert.equal(r.orderId,x.order.id);assert.equal(r.state,'pending');
  const ticket=x.b.ticket(x.u,r.ticketId);assert.equal(ticket.afterSalesId,r.id);assert.equal(ticket.messages[0].body,x.input.reason);
  assert.equal(x.a.create(x.u,x.input).id,r.id);assert.equal(x.a.create(x.u,{...x.input,requestKey:'other-click'}).id,r.id);assert.equal(x.s.records('ticket',x.u.id).length,1);
  assert.throws(()=>x.a.create(x.u,{...x.input,reason:'changed'}),/其他售后/);
  assert.equal(x.a.list(x.v).length,0);assert.throws(()=>x.a.create(x.v,x.input),/无权/);assert.throws(()=>x.a.list(x.u,true),/管理员/);
  const serialized=JSON.stringify(x.a.list(x.admin,true));for(const secret of ['account-private-name','account-private-password','intent'])assert(!serialized.includes(secret));
});
test('replacement commits inventory, report, notification and ticket atomically and is idempotent',t=>{
  const x=setup(t),r=x.a.create(x.u,x.input),next=x.next();x.b.ticketState(x.u,r.ticketId,{state:'closed',rating:5});
  const done=x.review(r.id,'replace',{inventoryId:next.id});assert.equal(done.state,'replaced');assert.equal(done.replacementId,next.id);assert.equal(done.reason,x.input.reason);assert.equal(done.reviewReason,'测试处理说明');
  assert.equal(x.s.get('SELECT state FROM inventory WHERE id=?',x.stock.id).state,'quarantine');assert.equal(x.s.get('SELECT user_id FROM inventory WHERE id=?',next.id).user_id,x.u.id);
  const ticket=x.b.ticket(x.u,r.ticketId);assert.equal(ticket.state,'closed');assert.equal(ticket.messages.length,2);assert.equal(ticket.rating,5);
  assert.equal(x.review(r.id,'replace',{inventoryId:next.id}).id,r.id);assert.equal(x.a.create(x.u,x.input).state,'replaced');assert.equal(x.b.ticket(x.u,r.ticketId).messages.length,2);
  assert.throws(()=>x.review(r.id,'refund'),/其他方式/);assert.throws(()=>x.review(r.id,'replace',{inventoryId:x.next().id}),/其他方式/);
  assert.equal(x.s.all("SELECT * FROM audit WHERE action='after-sales.resolve'").length,1);
});
test('refund uses the frozen order policy and revokes the complete linked entitlement once',t=>{
  const x=setup(t),r=x.a.create(x.u,x.input),device=x.b.activate(x.u,{code:x.b.revealCode(x.u,x.license.id).code,installation:'refund-device',name:'Test Mac',platform:'macos'});
  x.advance(2*86400000);const quote=x.a.quote(x.admin,{id:r.id});assert(quote.cashAmount>0&&quote.cashAmount<x.order.amount);
  const done=x.review(r.id,'refund');assert.equal(done.state,'refunded');assert.equal(done.amount,quote.cashAmount);assert.equal(done.creditToWallet,0);
  assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',x.order.id).state,'refunded');assert.equal(x.s.get('SELECT state FROM licenses WHERE id=?',x.license.id).state,'revoked');assert.equal(x.s.get('SELECT state FROM inventory WHERE id=?',x.stock.id).state,'quarantine');
  assert.throws(()=>x.b.config(device.deviceToken));assert.equal(x.review(r.id,'refund').refundId,done.refundId);assert.equal(x.s.records('refund',x.u.id).length,1);assert.equal(x.b.ticket(x.u,r.ticketId).state,'closed');
});
test('failure writing the linked ticket rolls back a replacement and leaves the report retryable',t=>{
  const x=setup(t),r=x.a.create(x.u,x.input),next=x.next(),reply=x.b.replyTicket.bind(x.b),before=x.s.all('SELECT * FROM audit').length;
  x.b.replyTicket=()=>{throw new Error('injected ticket write failure')};assert.throws(()=>x.review(r.id,'replace',{inventoryId:next.id}),/injected/);
  assert.equal(x.s.get('SELECT state FROM inventory WHERE id=?',x.stock.id).state,'assigned');assert.equal(x.s.get('SELECT state FROM inventory WHERE id=?',next.id).state,'available');assert.equal(x.a.list(x.u)[0].state,'pending');assert.equal(x.s.all('SELECT * FROM audit').length,before);
  x.b.replyTicket=reply;assert.equal(x.review(r.id,'replace',{inventoryId:next.id}).state,'replaced');
});
test('failure after a wallet refund rolls back the ledger, refund, revocation and report together',t=>{
  const x=setup(t),r=x.a.create(x.u,x.input);
  // Represent an already-settled wallet purchase, then inject a later receipt failure.
  x.s.run('INSERT INTO ledger VALUES(?,?,?,?,?,?)','fixture-credit',x.u.id,null,30000,'fixture',x.clock());
  x.s.run('INSERT INTO ledger VALUES(?,?,?,?,?,?)','fixture-debit',x.u.id,x.order.id,-x.order.amount,'purchase',x.clock());
  const balance=x.b.balance(x.u.id),reply=x.b.replyTicket.bind(x.b);x.b.replyTicket=()=>{throw new Error('receipt failed')};
  assert.throws(()=>x.review(r.id,'refund'),/receipt failed/);assert.equal(x.b.balance(x.u.id),balance);assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',x.order.id).state,'paid');assert.equal(x.s.get('SELECT state FROM licenses WHERE id=?',x.license.id).state,'active');assert.equal(x.s.records('refund',x.u.id).length,0);assert.equal(x.a.list(x.u)[0].state,'pending');
  x.b.replyTicket=reply;const done=x.review(r.id,'refund');assert.equal(x.b.balance(x.u.id),balance+done.amount);x.review(r.id,'refund');assert.equal(x.b.balance(x.u.id),balance+done.amount);
});
test('generic inventory replacement and generic approved refunds also close linked reports',t=>{
  for(const decision of ['replace','refund']){
    const x=setup(t),r=x.a.create(x.u,x.input);
    if(decision==='replace')x.b.replaceAccount(x.admin,{accountId:x.stock.id,inventoryId:x.next().id,reason:'库存页处理'});
    else{const refund=x.b.requestRefund(x.u,{orderId:x.order.id,reason:'订单页退款'});x.b.reviewRefund(x.admin,{refundId:refund.id,approve:true,reason:'订单审核通过'})}
    assert.equal(x.a.list(x.u)[0].state,decision==='replace'?'replaced':'refunded');assert.equal(x.b.ticket(x.u,r.ticketId).state,'closed');
  }
});
test('invalid replacement, expired or changed entitlement, pending refund and disabled owner are rejected',t=>{
  for(const change of ['stock','expiry','assignment','pending-refund','disabled']){
    const x=setup(t),r=x.a.create(x.u,x.input),next=x.next();
    if(change==='stock')x.s.run("UPDATE inventory SET state='quarantine' WHERE id=?",next.id);
    if(change==='expiry')x.advance(31*86400000);
    if(change==='assignment')x.s.run('UPDATE inventory SET license_id=NULL WHERE id=?',x.stock.id);
    if(change==='pending-refund')x.b.requestRefund(x.u,{orderId:x.order.id,reason:'退款等待审核'});
    if(change==='disabled')x.b.setUser(x.admin,{userId:x.u.id,disabled:true});
    assert.throws(()=>x.review(r.id,'replace',{inventoryId:next.id}),undefined,change);assert.equal(x.a.list(x.u)[0].state,'pending');
  }
});
test('rejection preserves delivery, closes the ticket and permits a new application',t=>{
  const x=setup(t),r=x.a.create(x.u,x.input);assert.throws(()=>x.a.review(x.u,{id:r.id,decision:'reject',reason:'no',confirmTest:true}),/管理员/);assert.throws(()=>x.a.review(x.admin,{id:r.id,decision:'reject',reason:'no'}),/确认/);
  assert.equal(x.review(r.id,'reject').state,'rejected');assert.equal(x.s.get('SELECT state FROM inventory WHERE id=?',x.stock.id).state,'assigned');
  const next=x.a.create(x.u,{...x.input,requestKey:'new-application'});assert.notEqual(next.id,r.id);assert.equal(next.state,'pending');
});
test('nested database rollback preserves the outer transaction and resets transaction depth',t=>{
  const x=setup(t);
  x.s.transaction(()=>{x.s.record('fixture','outer-first',x.u.id,{});assert.throws(()=>x.s.transaction(()=>{x.s.record('fixture','inner-failed',x.u.id,{});throw new Error('inner')}));x.s.record('fixture','outer-last',x.u.id,{})});
  assert.equal(x.s.records('fixture').length,2);assert.equal(x.s.transactionDepth,0);
  assert.throws(()=>x.s.transaction(()=>{x.s.transaction(()=>x.s.record('fixture','outer-rollback',x.u.id,{}));throw new Error('outer')}));assert.equal(x.s.records('fixture').length,2);assert.equal(x.s.transactionDepth,0);
});
test('pending reports survive reopening the local database with unchanged ownership',t=>{
  const x=setup(t),r=x.a.create(x.u,x.input),s=new Store(x.dir);
  try{const b=new Business(s,{clock:x.clock});assert.equal(b.afterSales.list(x.u)[0].id,r.id);assert.equal(b.afterSales.list(x.v).length,0);assert.equal(b.afterSales.review(x.admin,{id:r.id,decision:'reject',reason:'重启后处理',confirmTest:true}).state,'rejected')}finally{s.close()}
});
test('HTTP report and admin resolution enforce authentication, roles, origins and result privacy',async t=>{
  const dir=mkdtempSync(join(tmpdir(),'chenglu-after-sales-http-')),app=createServer({folder:dir,port:0}),x=seed(app.store,app.business);
  const token=app.business.login({email:x.u.email,password}).token,other=app.business.login({email:x.v.email,password}).token;
  const admin=app.business.createUser({email:'operator@example.test',password},'admin'),adminToken=app.business.login({email:admin.email,password}).token;
  await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve)});t.after(async()=>{await new Promise(resolve=>app.server.close(resolve));app.store.close();rmSync(dir,{recursive:true,force:true})});
  const base='http://127.0.0.1:'+app.server.address().port;
  async function call(path,body,auth=token,headers={}){const r=await fetch(base+'/api'+path,{method:body===undefined?'GET':'POST',headers:{'Content-Type':'application/json',...(auth?{Authorization:'Bearer '+auth}:{}),...headers},body:body===undefined?undefined:JSON.stringify(body)});return {status:r.status,value:await r.json()}}
  assert.equal((await call('/accounts/after-sales',x.input,'')).status,401);assert.equal((await call('/accounts/after-sales',x.input,other)).status,403);
  const r=(await call('/accounts/after-sales',x.input)).value.data;
  assert.equal((await call('/admin/after-sales',undefined)).status,403);assert.equal((await call('/accounts/after-sales',undefined,other)).value.data.length,0);
  const review={id:r.id,decision:'refund',reason:'本机HTTP验收',confirmTest:true};assert.equal((await call('/admin/after-sales/review',review,adminToken,{Origin:'https://external.test'})).status,403);
  assert((await call('/admin/after-sales/quote',{id:r.id},adminToken)).value.data.canRequest);assert.equal((await call('/admin/after-sales/review',review,adminToken)).value.data.state,'refunded');
  const rows=(await call('/accounts/after-sales')).value.data;assert.equal(rows[0].state,'refunded');assert(!JSON.stringify(rows).includes('account-private-password'));
});
