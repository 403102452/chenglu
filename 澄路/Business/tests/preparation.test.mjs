import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {randomUUID,verify} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {createServer} from '../src/server.mjs';
const password='Preparation-fixture-password-42';
function seed(s,b,plan='bundle'){
  const u=b.createUser({email:'prepare@example.test',password}),admin=s.get("SELECT * FROM users WHERE role='admin'");b.accept(u,{version:b.agreement,accepted:true});
  const o=b.createOrder(u,{planId:plan,requestKey:'preparation-fixture'});b.sandboxPay(u,{orderId:o.id,confirmTest:true});
  const l=s.get('SELECT * FROM licenses WHERE order_id=?',o.id),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'preparation',name:'Test Mac',platform:'macos'});
  const read=()=>{const nonce=randomUUID(),e=b.preparation(d.deviceToken,{nonce});assert(verify(null,Buffer.from(e.payload,'base64'),s.keys.publicKey,Buffer.from(e.signature,'base64')));return JSON.parse(Buffer.from(e.payload,'base64'))};return {u,admin,o,l,d,read};
}
function setup(t,plan){const folder=mkdtempSync(join(tmpdir(),'chenglu-preparation-')),s=new Store(folder);let now=Date.now();const b=new Business(s,{clock:()=>now});t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});return {folder,s,b,...seed(s,b,plan),advance:ms=>now+=ms}}
test('preparation reports missing stock until assigned and never includes account or proxy credentials',t=>{
  const x=setup(t);let p=x.read();assert.equal(p.accountRequired,true);assert.equal(p.accountAssigned,false);assert.equal(p.availableExits,0);
  const stock=x.b.inventory(x.admin,{label:'fixture',username:'never-in-status-user',password:'never-in-status-password',testOnly:true});x.b.assignAccount(x.admin,{licenseId:x.l.id,inventoryId:stock.id});p=x.read();assert.equal(p.accountAssigned,true);assert.equal(p.deviceId,x.d.deviceId);assert.equal(p.topic,'device-preparation');assert.equal(p.expiresAt-p.issuedAt,60000);assert(!JSON.stringify(p).includes('never-in-status'));
});
test('self-supplied plan does not require an account and natural expiry or device revocation denies status',t=>{
  const local=setup(t,'personal');assert.equal(local.read().accountRequired,false);assert.equal(local.read().accountAssigned,false);assert.equal(local.read().license.expiresAt,null);
  const x=setup(t);x.advance(31*86400000);assert.throws(()=>x.read(),/到期/);
  local.b.unbind(local.u,local.d.deviceId);assert.throws(()=>local.read(),/凭据/);
});
test('invalid requests, suspended owners and replaced device credentials cannot obtain readiness',t=>{
  const x=setup(t);assert.throws(()=>x.b.preparation(x.d.deviceToken,{nonce:'bad'}),/请求/);
  x.b.activate(x.u,{code:x.b.revealCode(x.u,x.l.id).code,installation:'preparation',name:'same Mac',platform:'macos'});assert.throws(()=>x.read(),/凭据/);
  const y=setup(t);y.b.setUser(y.admin,{userId:y.u.id,disabled:true});assert.throws(()=>y.read(),/凭据/);
});
test('Node preparation envelope verifies with the actual Swift parser',t=>{
  const x=setup(t),nonce=randomUUID(),e=x.b.preparation(x.d.deviceToken,{nonce}),payload=join(x.folder,'envelope.json'),key=join(x.folder,'key.pem');writeFileSync(payload,JSON.stringify(e));writeFileSync(key,x.s.keys.publicKey);
  const result=execFileSync(resolve('.build/core-tests'),['--preparation-verify',payload,key,x.d.deviceId,nonce],{encoding:'utf8'});assert(result.includes('Verified signed preparation status'));
});
test('HTTP readiness accepts only device authentication and rejects foreign origins',async t=>{
  const folder=mkdtempSync(join(tmpdir(),'chenglu-preparation-http-')),app=createServer({folder,port:0}),x=seed(app.store,app.business);
  t.after(async()=>{if(app.server.listening)await new Promise(resolve=>app.server.close(resolve));app.store.close();rmSync(folder,{recursive:true,force:true})});
  await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve)});
  const url='http://127.0.0.1:'+app.server.address().port+'/api/device/preparation',body=JSON.stringify({nonce:randomUUID()});
  const call=(token,origin)=>fetch(url,{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token,...(origin?{Origin:origin}:{})},body});
  assert.equal((await call('invalid')).status,401);assert.equal((await call(app.business.login({email:x.u.email,password}).token)).status,401);assert.equal((await call(x.d.deviceToken,'https://external.test')).status,403);
  const response=await call(x.d.deviceToken);assert.equal(response.status,200);const data=JSON.parse(Buffer.from((await response.json()).data.payload,'base64'));assert.equal(data.deviceId,x.d.deviceId);
});

test('a ticking server clock cannot issue a readiness lifetime longer than 60 seconds',t=>{
 const x=setup(t);let now=Date.now();x.b.now=()=>now++;
 const p=x.read();assert.equal(p.expiresAt-p.issuedAt,60000);
});
test('preparation attests binding and rejects a different hardware identity',t=>{
 const x=setup(t);const p=x.read();assert.equal(p.installation,'preparation');
 assert.throws(()=>x.b.preparation(x.d.deviceToken,{nonce:randomUUID(),installation:'mac-'+'b'.repeat(64)}),/其他电脑/);
});
