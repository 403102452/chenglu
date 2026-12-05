import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID,verify} from 'node:crypto';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {createServer} from '../src/server.mjs';
import {deviceNetworkStatus} from '../src/network-status.mjs';
const password='Managed-network-fixture-42';
function fixture(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-managed-network-')),s=new Store(folder),b=new Business(s);
 t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});
 const admin=s.get("SELECT * FROM users WHERE role='admin'");
 function customer(email){const u=b.createUser({email,password});b.accept(u,{version:b.agreement,accepted:true});const o=b.createOrder(u,{planId:'bundle',requestKey:'fixture'});b.sandboxPay(u,{orderId:o.id,confirmTest:true});const l=s.get('SELECT * FROM licenses WHERE order_id=?',o.id);const d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:email,name:'Fixture',platform:'macos'});return {u,l,d}}
 const stock=secret=>b.managedExits.save(admin,{name:'Shared fixed exit',expectedIPv4:'203.0.113.7',testOnly:true,provider:{proxies:[{name:'entry',type:'socks5',server:'127.0.0.1',port:31000,username:secret,password:'synthetic-'+secret}]}});
 const assign=(x,who)=>b.managedExits.assign(admin,{stockId:x.id,generation:x.generation,licenseId:who.l.id});
 const config=who=>JSON.parse(Buffer.from(b.config(who.d.deviceToken).payload,'base64'));
 return {s,b,admin,customer,stock,assign,config};
}

function feed(x,who){const nonce=randomUUID(),e=deviceNetworkStatus(x.b,who.d.deviceToken,{nonce}),data=Buffer.from(e.payload,'base64');assert.ok(verify(null,data,x.s.keys.publicKey,Buffer.from(e.signature,'base64')));const f=JSON.parse(data);assert.equal(f.nonce,nonce);assert.equal(f.deviceId,who.d.deviceId);assert.equal(f.licenseId,who.l.id);assert.equal(f.topic,'device-network');assert.equal(f.expiresAt-f.issuedAt,30000);return f}
test('signed device status includes only own managed assignment, not BYO or another owner',t=>{
 const x=fixture(t),a=x.customer('one@example.test'),b=x.customer('two@example.test');x.assign(x.stock('one'),a);x.assign(x.stock('two'),b);
 x.b.saveExit(a.u,{name:'BYO',provider:{proxies:[{name:'self',type:'socks5',server:'127.0.0.1',port:31001}]}});
 const f=feed(x,a);assert.equal(f.items.length,1);const r=f.items[0];assert.equal(r.state,'not-connected');assert.equal(r.authority,'not-connected');assert.equal(r.usage,null);assert.equal(r.connections,null);assert.equal(r.enabled,null);assert.equal(r.policy.monthlyBytes,null);assert.equal(r.policy.video,'unspecified');
 const raw=JSON.stringify(f);for(const value of ['synthetic-one','provider','password',a.d.deviceToken])assert.ok(!raw.includes(value));
 assert.notEqual(feed(x,b).items[0].id,r.id);
});
test('revoked managed assignment remains visible when config removes it',t=>{
 const x=fixture(t),a=x.customer('one@example.test'),assignment=x.assign(x.stock('one'),a);
 x.b.managedExits.revoke(x.admin,{stockId:assignment.id,assignmentId:assignment.assignmentId,reason:'fixture'});
 assert.equal(x.config(a).exits.length,0);const r=feed(x,a).items[0];assert.equal(r.entitlement,'revoked');assert.equal(r.enabled,null);
});
test('nonce and device authentication fail before returning a signed feed',t=>{
 const x=fixture(t),a=x.customer('one@example.test');
 for(const nonce of [null,'',123,'bad','-'.repeat(36),[]])assert.throws(()=>deviceNetworkStatus(x.b,a.d.deviceToken,{nonce}));
 assert.throws(()=>deviceNetworkStatus(x.b,'invalid',{nonce:randomUUID()}));
 x.s.run('UPDATE devices SET revoked=1 WHERE id=?',a.d.deviceId);assert.throws(()=>feed(x,a));
});
test('real local-sandbox HTTP route requires bearer, rejects cross-origin and returns signed feed',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-network-route-')),app=createServer({folder,ingressOptions:null});
 t.after(async()=>{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const b=app.business,u=b.createUser({email:'route@example.test',password});b.accept(u,{version:b.agreement,accepted:true});const o=b.createOrder(u,{planId:'bundle',requestKey:'fixture'});b.sandboxPay(u,{orderId:o.id,confirmTest:true});const l=app.store.get('SELECT * FROM licenses WHERE order_id=?',o.id),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'fixture',name:'Fixture',platform:'macos'});
 await new Promise(r=>app.server.listen(0,'127.0.0.1',r));const url=`http://127.0.0.1:${app.server.address().port}/api/device/network-status`,body=JSON.stringify({nonce:randomUUID()});
 assert.equal((await fetch(url,{method:'POST',headers:{'Content-Type':'application/json'},body})).status,401);
 const headers={'Content-Type':'application/json',Authorization:'Bearer '+d.deviceToken};const response=await fetch(url,{method:'POST',headers,body});assert.equal(response.status,200);const e=(await response.json()).data;assert.ok(verify(null,Buffer.from(e.payload,'base64'),app.store.keys.publicKey,Buffer.from(e.signature,'base64')));assert.equal(JSON.parse(Buffer.from(e.payload,'base64')).mode,'local-sandbox');
 assert.equal((await fetch(url,{method:'POST',headers:{...headers,Origin:'https://external.invalid'},body})).status,403);
});
test('measured receipt decays to unknown while revoked row retains stop acknowledgement',t=>{
 const x=fixture(t),a=x.customer('meter@example.test');x.assign(x.stock('meter'),a);const r=x.s.records('exit',a.u.id)[0],now=Date.now();x.b.now=()=>now;
 x.s.record('exit',r.id,r.owner,{...r.data,ingressJobId:'fixture-job'});
 const diagnostics={clientEntry:{state:'observed',measuredAt:now},entryExit:{state:'same-host',measuredAt:now},exitTarget:{state:'http-denied',httpStatus:403,measuredAt:now,body:'PRIVATE_TARGET_CONTENT'}};
 const receipt={diagnostics,binding:'fixture-binding',expires:now+90000,enabled:true,connections:2,usage:{period:'2026-12',uploadBytes:123,downloadBytes:456}};
 x.s.record('ingress-job','fixture-job',a.u.id,{binding:'fixture-binding',state:'active',checkedAt:now,receipt});
 const item=feed(x,a).items[0];assert.deepEqual(item.usage,receipt.usage);assert.equal(item.connections,2);assert.equal(item.enabled,true);assert.equal(item.diagnostics.exitTarget.state,'http-denied');assert.equal(item.state,'active');assert.ok(!JSON.stringify(item).includes('PRIVATE_TARGET_CONTENT'));
 for(const state of ['upstream-connected','upstream-denied','upstream-tls-failed','upstream-connect-failed','upstream-timeout']){
  receipt.diagnostics={...diagnostics,entryExit:{state,measuredAt:now,password:'PRIVATE'},exitTarget:{state:'upstream-unavailable',measuredAt:now}};
  x.s.record('ingress-job','fixture-job',a.u.id,{binding:'fixture-binding',state:'active',checkedAt:now,receipt});const projected=feed(x,a).items[0];assert.equal(projected.diagnostics.entryExit.state,state);assert.equal(projected.diagnostics.exitTarget.state,'upstream-unavailable');assert.equal(projected.state,'active');assert(!JSON.stringify(projected).includes('PRIVATE'));
 }
 x.b.now=()=>now+15000;const stale=feed(x,a).items[0];assert.equal(stale.state,'unknown');assert.equal(stale.usage,null);assert.equal(stale.enabled,null);assert.equal(stale.diagnostics.exitTarget.state,'unknown');
 x.b.now=()=>now;x.s.record('exit',r.id,r.owner,{...r.data,active:false,ingressJobId:'fixture-job'});
 x.s.record('ingress-job','fixture-job',a.u.id,{binding:'fixture-binding',state:'stopped',checkedAt:now,receipt:{...receipt,enabled:false,connections:0}});
 const stopped=feed(x,a).items[0];assert.equal(stopped.entitlement,'revoked');assert.equal(stopped.state,'stopped');assert.equal(stopped.enabled,false);assert.equal(stopped.connections,0);
});
