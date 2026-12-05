import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {AccountLogin} from '../src/account-login.mjs';
import {createServer} from '../src/server.mjs';
const password='Local-login-task-password-42';
function seed(s,b){
 const u=b.createUser({email:'task@example.test',password}),v=b.createUser({email:'other@example.test',password}),admin=s.get("SELECT * FROM users WHERE role='admin'");
 b.accept(u,{version:b.agreement,accepted:true});b.accept(v,{version:b.agreement,accepted:true});
 const stock=b.inventory(admin,{label:'登录流程测试库存',username:'fixture-account',password:'fixture-secret-never-sent',testOnly:true}),order=b.createOrder(u,{planId:'bundle',requestKey:'login-fixture'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});
 const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),tasks=new AccountLogin(b);
 const input={accountId:stock.id,requestKey:'test-request-0001',kind:'login',confirmTest:true};
 const nonce=id=>{const url=tasks.open(u,{id}).url,p=new URLSearchParams(url.split('#')[1]);return {id:p.get('id'),nonce:p.get('nonce')}};
 return {u,v,admin,stock,order,license,tasks,input,nonce};
}
function setup(t){const dir=mkdtempSync(join(tmpdir(),'chenglu-account-login-')),s=new Store(dir);let now=Date.now();const b=new Business(s,{clock:()=>now});t.after(()=>{s.close();rmSync(dir,{recursive:true,force:true})});return {dir,s,b,...seed(s,b),advance:ms=>now+=ms,clock:()=>now}}
test('account tasks are idempotent, scoped to an owned entitlement, and never expose secrets in status',t=>{
 const x=setup(t),first=x.tasks.start(x.u,x.input);assert.equal(first.state,'pending');assert.equal(first.externalLoginConfigured,false);assert.equal(first.scope,'local-sandbox');
 assert.equal(x.tasks.start(x.u,x.input).id,first.id);assert.throws(()=>x.tasks.start(x.u,{...x.input,kind:'invite'}),/其他内容/);assert.throws(()=>x.tasks.start(x.u,{...x.input,requestKey:'another-request'}),/进行中/);
 const output=JSON.stringify(x.tasks.list(x.u));assert(!output.includes('nonce'));assert(!output.includes('fixture-secret'));assert(!output.includes('secret'));
 const open=x.tasks.open(x.u,{id:first.id});assert(open.url.startsWith('/account-login-test#'));assert(!open.url.includes('?'));assert.equal(x.tasks.context(x.nonce(first.id)).id,first.id);
});
test('simulated success and failure are terminal, auditable, and cannot claim third-party authentication',t=>{
 const x=setup(t),first=x.tasks.start(x.u,x.input),auth=x.nonce(first.id),done=x.tasks.complete({...auth,outcome:'success',confirmTest:true});
 assert.equal(done.state,'completed');assert.equal(done.resultScope,'local-sandbox');assert.equal(done.externalLoginConfigured,false);assert(done.detail.includes('不代表第三方'));
 assert.throws(()=>x.tasks.complete({...auth,outcome:'success',confirmTest:true}),/重复提交/);assert.throws(()=>x.tasks.cancel(x.u,{id:first.id}),/不能取消/);
 const second=x.tasks.start(x.u,{...x.input,requestKey:'second-request-02',kind:'invite'});assert.equal(x.tasks.complete({...x.nonce(second.id),outcome:'failure',confirmTest:true}).state,'failed');
 assert.equal(x.s.all("SELECT * FROM audit WHERE action='account.login.finish'").length,2);assert.equal(x.b.messages(x.u).filter(m=>m.title==='本机账号测试任务已结束').length,2);
});
test('cancellation and expiration invalidate callbacks and are stable on repeated status checks',t=>{
 const x=setup(t),first=x.tasks.start(x.u,x.input),auth=x.nonce(first.id);assert.equal(x.tasks.cancel(x.u,{id:first.id}).state,'cancelled');assert.equal(x.tasks.cancel(x.u,{id:first.id}).state,'cancelled');assert.equal(x.tasks.context(auth).state,'cancelled');assert.throws(()=>x.tasks.complete({...auth,outcome:'success',confirmTest:true}));
 const second=x.tasks.start(x.u,{...x.input,requestKey:'expiry-request-02'}),later=x.nonce(second.id);x.advance(300001);assert.equal(x.tasks.context(later).state,'expired');assert.equal(x.tasks.status(x.u,{id:second.id}).state,'expired');assert.throws(()=>x.tasks.open(x.u,{id:second.id}));assert.equal(x.s.all("SELECT * FROM audit WHERE action='account.login.expired'").length,1);
});
test('cross-account access, missing confirmation and forged or absent callback credentials are rejected',t=>{
 const x=setup(t);assert.throws(()=>x.tasks.start(x.u,{...x.input,confirmTest:false}));assert.throws(()=>x.tasks.start(x.v,x.input));const first=x.tasks.start(x.u,x.input),auth=x.nonce(first.id);
 for(const method of ['status','open','cancel'])assert.throws(()=>x.tasks[method](x.v,{id:first.id}),/无权/);
 assert.throws(()=>x.tasks.context({...auth,nonce:'wrong'}),/无效/);assert.throws(()=>x.tasks.complete({id:first.id,outcome:'success',confirmTest:true}));assert.throws(()=>x.tasks.complete({...auth,outcome:'actual-third-party-login',confirmTest:true}));assert.equal(x.tasks.status(x.u,{id:first.id}).state,'pending');
});
test('refund, replacement, account suspension and entitlement expiry revoke pending task links',t=>{
 for(const change of ['refund','replace','suspend','expire']){
  const x=setup(t),first=x.tasks.start(x.u,x.input),auth=x.nonce(first.id);
  if(change==='refund'){const r=x.b.requestRefund(x.u,{orderId:x.order.id,reason:'测试撤销'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'测试'})}
  if(change==='replace'){const next=x.b.inventory(x.admin,{label:'新测试库存',username:'new-user',password:'new-password',testOnly:true});x.b.replaceAccount(x.admin,{accountId:x.stock.id,inventoryId:next.id,reason:'测试换号'})}
  if(change==='suspend')x.b.setUser(x.admin,{userId:x.u.id,disabled:true});
  if(change==='expire'){x.s.run('UPDATE licenses SET expires=? WHERE id=?',x.clock()+60000,x.license.id);x.advance(60001)}
  assert.throws(()=>x.tasks.context(auth),/撤销/,change);assert.equal(x.s.recordByID('account-login',first.id).data.state,'revoked');assert.throws(()=>x.tasks.complete({...auth,outcome:'success',confirmTest:true}));
 }
});
test('pending task and encrypted callback credential survive service restart',t=>{
 const x=setup(t),first=x.tasks.start(x.u,x.input),auth=x.nonce(first.id),reopened=new Store(x.dir);
 try{const tasks=new AccountLogin(new Business(reopened,{clock:x.clock}));assert.equal(tasks.status(x.u,{id:first.id}).state,'pending');assert.equal(new URLSearchParams(tasks.open(x.u,{id:first.id}).url.split('#')[1]).get('nonce'),auth.nonce);assert.equal(tasks.complete({...auth,outcome:'success',confirmTest:true}).state,'completed')}finally{reopened.close()}
});
test('new task rate is bounded while retries keep their original identity',t=>{
 const x=setup(t);for(let i=0;i<10;i++){const input={...x.input,requestKey:'bounded-request-'+i},task=x.tasks.start(x.u,input);assert.equal(x.tasks.start(x.u,input).id,task.id);x.tasks.cancel(x.u,{id:task.id})}
 assert.throws(()=>x.tasks.start(x.u,{...x.input,requestKey:'eleventh-request'}),/频繁/);x.advance(3600001);assert.equal(x.tasks.start(x.u,{...x.input,requestKey:'after-reset-request'}).state,'pending');
});
test('HTTP account task lifecycle uses only same-origin local callbacks with owner authentication',async t=>{
 const dir=mkdtempSync(join(tmpdir(),'chenglu-login-http-')),app=createServer({folder:dir,port:0}),x=seed(app.store,app.business),token=app.business.login({email:x.u.email,password}).token,other=app.business.login({email:x.v.email,password}).token;
 await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve)});t.after(async()=>{await new Promise(resolve=>app.server.close(resolve));app.store.close();rmSync(dir,{recursive:true,force:true})});
 const base='http://127.0.0.1:'+app.server.address().port;
 async function call(path,body,auth=token,headers={}){const r=await fetch(base+'/api'+path,{method:body===undefined?'GET':'POST',headers:{'Content-Type':'application/json',...(auth?{Authorization:'Bearer '+auth}:{}),...headers},body:body===undefined?undefined:JSON.stringify(body)});return {status:r.status,value:await r.json()}}
 const html=await fetch(base+'/account-login-test');assert.equal(html.status,200);assert.equal(html.headers.get('referrer-policy'),'no-referrer');assert((await html.text()).includes('不会登录 Claude'));
 assert.equal((await call('/accounts/login/start',x.input,'')).status,401);const task=(await call('/accounts/login/start',x.input)).value.data;
 assert.equal((await call('/accounts/login/open',{id:task.id},other)).status,403);const link=(await call('/accounts/login/open',{id:task.id})).value.data.url,auth=Object.fromEntries(new URLSearchParams(link.split('#')[1]));
 assert.equal((await call('/account-login/context',auth,'')).value.data.state,'pending');assert.equal((await call('/account-login/complete',{...auth,outcome:'success',confirmTest:true},'',{Origin:'https://external.example'})).status,403);
 assert.equal((await call('/account-login/complete',{...auth,outcome:'success',confirmTest:true},'')).value.data.state,'completed');assert.equal((await call('/accounts/login-tasks')).value.data[0].state,'completed');
});
