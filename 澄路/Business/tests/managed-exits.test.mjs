import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {verify} from 'node:crypto';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {createServer} from '../src/server.mjs';
const password='Local-managed-exits-test-42';
const input=(suffix='1')=>({name:'测试出口 '+suffix,expectedIPv4:'203.0.113.'+suffix,testOnly:true,provider:{proxies:[{name:'线路1',type:'socks5',server:'127.0.0.1',port:29000+Number(suffix),username:'fixture',password:'synthetic-secret-'+suffix},{name:'线路2',type:'socks5',server:'127.0.0.1',port:29100+Number(suffix),username:'fixture',password:'other-synthetic-'+suffix}]}});
function seed(s,b){
 const admin=s.get("SELECT * FROM users WHERE role='admin'");
 function customer(email,plan='bundle'){const u=b.createUser({email,password});b.accept(u,{version:b.agreement,accepted:true});const order=b.createOrder(u,{planId:plan,requestKey:'purchase-fixture'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});const l=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),code=b.revealCode(u,l.id).code,device=b.activate(u,{code,installation:'fixture-install',name:'Test Mac',platform:'macos'});return {u,l,device,order}}
 return {admin,a:customer('one@example.test'),v:customer('two@example.test'),plain:customer('plain@example.test','personal')};
}
function setup(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-managed-exits-')),s=new Store(folder);let now=Date.now();const b=new Business(s,{clock:()=>now});t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});return {folder,s,b,m:b.managedExits,...seed(s,b),advance:ms=>now+=ms,clock:()=>now}}
function assign(x,stock,who=x.a){return x.m.assign(x.admin,{stockId:stock.id,generation:stock.generation,licenseId:who.l.id})}
const payload=(b,token)=>JSON.parse(Buffer.from(b.config(token).payload,'base64'));
function revoke(x,stock){return x.m.revoke(x.admin,{stockId:stock.id,assignmentId:stock.assignmentId,reason:'本机测试撤销'})}
test('managed exit allocation is exclusive, idempotent and included only in the bound signed device config',t=>{
 const x=setup(t),saved=x.m.save(x.admin,input()),stock=assign(x,saved),again=assign(x,saved);
 assert.equal(stock.assignmentId,again.assignmentId);assert.equal(stock.routeCount,2);assert.throws(()=>assign(x,saved,x.v),/已分配/);
 const envelope=x.b.config(x.a.device.deviceToken),value=JSON.parse(Buffer.from(envelope.payload,'base64'));
 assert(verify(null,Buffer.from(envelope.payload,'base64'),x.s.keys.publicKey,Buffer.from(envelope.signature,'base64')));assert.equal(value.exits.length,1);assert.equal(value.exits[0].provider.proxies.length,2);assert.equal(value.exits[0].expectedIPv4,'203.0.113.1');assert.equal(value.policy.crossExitFailover,false);assert(value.expiresAt-value.issuedAt<=900000);
 assert.equal(payload(x.b,x.v.device.deviceToken).exits.length,0);assert.equal(x.b.listExits(x.a.u)[0].source,'managed');
 assert(!JSON.stringify(x.m.list(x.admin)).includes('synthetic-secret'));assert(!JSON.stringify(x.b.listExits(x.a.u)).includes('secret'));assert(!JSON.stringify(x.s.all('SELECT * FROM audit')).includes('synthetic-secret'));
});
test('non-admin mutation, self-edit, self-delete and cross-license consumption are rejected',t=>{
 const x=setup(t),stock=assign(x,x.m.save(x.admin,input())),exit=x.b.listExits(x.a.u)[0];
 for(const method of ['save','assign','revoke','list'])assert.throws(()=>x.m[method](x.a.u,{}),/管理员/);
 assert.throws(()=>x.b.saveExit(x.a.u,{...input(),id:exit.id}),/不能自行修改/);assert.throws(()=>x.b.deleteExit(x.a.u,exit.id),/管理员/);
 const order=x.b.createOrder(x.a.u,{planId:'personal',requestKey:'different-license'});x.b.sandboxPay(x.a.u,{orderId:order.id,confirmTest:true});const l=x.s.get('SELECT * FROM licenses WHERE order_id=?',order.id),device=x.b.activate(x.a.u,{code:x.b.revealCode(x.a.u,l.id).code,installation:'another-install',name:'Other Mac',platform:'macos'});
 assert.equal(payload(x.b,device.deviceToken).exits.length,0);assert.equal(stock.licenseId,x.a.l.id);
});
test('plan slots and combined five-exit limit are enforced before allocation',t=>{
 const x=setup(t),first=x.m.save(x.admin,input());assert.throws(()=>assign(x,first,x.plain),/名额/);
 assign(x,first);const second=x.m.save(x.admin,input('2'));assert.throws(()=>assign(x,second),/名额/);
 for(let i=0;i<5;i++)x.b.saveExit(x.v.u,{name:'self-'+i,provider:input().provider});assert.throws(()=>assign(x,second,x.v),/5个/);
 const terms=x.s.recordByID('license-terms',x.a.l.id+':terms');assert.equal(terms.data.managedExitSlots,1);
});
test('revocation removes signed delivery, quarantines old credentials and prevents stale revoke from affecting new allocation',t=>{
 const x=setup(t),original=input(),stock=assign(x,x.m.save(x.admin,original)),before=x.s.revision();
 revoke(x,stock);assert(x.s.revision()>before);assert.equal(payload(x.b,x.a.device.deviceToken).exits.length,0);assert.equal(x.b.listExits(x.a.u)[0].active,false);
 assert.throws(()=>assign(x,{...stock,generation:1},x.v),/隔离/);assert.throws(()=>x.m.save(x.admin,{...original,id:stock.id,generation:1,confirmRotated:true}),/曾经交付/);
 const fresh={...input('3'),expectedIPv4:original.expectedIPv4,id:stock.id,generation:1};assert.throws(()=>x.m.save(x.admin,fresh),/轮换/);
 const updated=x.m.save(x.admin,{...fresh,confirmRotated:true});assert.throws(()=>assign(x,{...updated,generation:1},x.v),/已更新/);
 const next=assign(x,updated,x.v);assert.equal(revoke(x,stock).originalAlreadyRevoked,true);assert.equal(x.m.stock(stock.id).data.assignmentId,next.assignmentId);assert.equal(payload(x.b,x.v.device.deviceToken).exits.length,1);
});
test('renaming delivered routes cannot bypass quarantine but independent credentials may share IP',t=>{
 const x=setup(t),original=input(),stock=assign(x,x.m.save(x.admin,original));revoke(x,stock);
 const changed=structuredClone(original);changed.provider.proxies.forEach(p=>{p.name+='renamed';p.udp=true});assert.throws(()=>x.m.save(x.admin,{...changed,id:stock.id,generation:1,confirmRotated:true}),/曾经交付/);
 const shared=x.m.save(x.admin,{...input('2'),expectedIPv4:original.expectedIPv4});assert.equal(shared.expectedIPv4,original.expectedIPv4);
 assert.throws(()=>x.m.save(x.admin,{...original,expectedIPv4:'203.0.113.9'}),/曾经交付/);
});
test('two available inventory records cannot deliver the same upstream credential to different customers',t=>{
 const x=setup(t),first=x.m.save(x.admin,input()),second=x.m.save(x.admin,{...input(),name:'duplicate-stock',expectedIPv4:'203.0.113.2'});
 assign(x,first);assert.throws(()=>assign(x,second,x.v),/另一份记录交付/);assert.equal(payload(x.b,x.v.device.deviceToken).exits.length,0);
});
test('refund, suspension and expiry close the allocation and preserve quarantine history',t=>{
 for(const reason of ['refund','suspend','expiry']){
  const x=setup(t),stock=assign(x,x.m.save(x.admin,input()));
  if(reason==='refund'){const r=x.b.requestRefund(x.a.u,{orderId:x.a.order.id,reason:'fixture'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'})}
  if(reason==='suspend')x.b.setUser(x.admin,{userId:x.a.u.id,disabled:true});
  if(reason==='expiry')x.advance(31*86400000);
  assert.equal(x.m.list(x.admin)[0].state,'quarantine',reason);assert.throws(()=>x.b.config(x.a.device.deviceToken));assert.equal(x.s.recordByID('exit-assignment',stock.assignmentId).data.active,false);
 }
});
test('same-plan renewal transfers the exact assignment without new credentials or cross-exit failover',t=>{
 const x=setup(t),stock=assign(x,x.m.save(x.admin,input())),order=x.b.createOrder(x.a.u,{planId:'bundle',requestKey:'renewal-fixture'});x.b.sandboxPay(x.a.u,{orderId:order.id,confirmTest:true});const next=x.s.get('SELECT * FROM licenses WHERE order_id=?',order.id);
 x.advance(30*86400000+1);const config=payload(x.b,x.a.device.deviceToken);
 assert.equal(config.licenseId,next.id);assert.equal(config.exits.length,1);assert.equal(x.m.stock(stock.id).data.assignmentId,stock.assignmentId);assert.equal(x.m.stock(stock.id).data.licenseId,next.id);assert.equal(x.s.all("SELECT * FROM audit WHERE action='exit.renew'").length,1);
 x.b.config(x.a.device.deviceToken);assert.equal(x.s.all("SELECT * FROM audit WHERE action='exit.renew'").length,1);
});
test('inventory allocation survives restart and route payloads reject executable configuration envelopes',t=>{
 const x=setup(t),stock=assign(x,x.m.save(x.admin,input())),s=new Store(x.folder);
 try{const b=new Business(s,{clock:x.clock});assert.equal(b.managedExits.list(x.admin)[0].assignmentId,stock.assignmentId);assert.equal(payload(b,x.a.device.deviceToken).exits.length,1)}finally{s.close()}
 for(const mutate of [p=>p.rules=['MATCH,DIRECT'],p=>p.proxies[0]['dialer-proxy']='DIRECT',p=>p.proxies[0].server='::1',p=>p.proxies[0].port=0,p=>p.proxies.push({...p.proxies[0],name:'another-name'})]){
  const value=input('8');mutate(value.provider);assert.throws(()=>x.m.save(x.admin,value));
 }
});
test('HTTP managed exit flow enforces admin and Origin boundaries and never sends stock secrets in lists',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-exit-http-')),app=createServer({folder,port:0}),x=seed(app.store,app.business),admin=app.business.createUser({email:'operator@example.test',password},'admin');
 const token=app.business.login({email:admin.email,password}).token,user=app.business.login({email:x.a.u.email,password}).token;
 await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve)});t.after(async()=>{await new Promise(resolve=>app.server.close(resolve));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const base='http://127.0.0.1:'+app.server.address().port;
 async function call(path,body,auth=token,extra={}){const r=await fetch(base+'/api'+path,{method:body===undefined?'GET':'POST',headers:{Authorization:'Bearer '+auth,'Content-Type':'application/json',...extra},body:body===undefined?undefined:JSON.stringify(body)});return {status:r.status,value:await r.json()}}
 assert.equal((await call('/admin/exit-stock',input(),user)).status,403);assert.equal((await call('/admin/exit-stock',input(),token,{Origin:'https://other.example'})).status,403);
 const saved=(await call('/admin/exit-stock',input())).value.data,stock=(await call('/admin/exit-stock/assign',{stockId:saved.id,generation:saved.generation,licenseId:x.a.l.id})).value.data;
 const delivered=(await call('/exits',undefined,user)).value.data[0];assert.equal(delivered.source,'managed');assert.equal(delivered.network.authority.enforced,false);assert.equal(delivered.network.usage.downloadBytes,null);
 const asset=await fetch(base+'/managed-network.js');assert.equal(asset.status,200);assert.match(await asset.text(),/function managedNetworkHTML/);assert(!JSON.stringify((await call('/admin/exit-stock')).value).includes('synthetic-secret'));
 assert.equal((await call('/admin/exit-stock/revoke',{stockId:stock.id,assignmentId:stock.assignmentId,reason:'HTTP fixture'})).value.data.state,'quarantine');assert.equal((await call('/exits',undefined,user)).value.data[0].active,false);
});
