import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import vm from 'node:vm';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {createServer} from '../src/server.mjs';
const password='Recovery-test-password-42';
function seed(s,b){
 const u=b.createUser({email:'restore@example.test',password}),v=b.createUser({email:'other@example.test',password});
 for(const user of [u,v])b.accept(user,{version:b.agreement,accepted:true});
 const l=b.trial(u),code=b.revealCode(u,l.id).code,d=b.activate(u,{code,installation:'forgotten-installation',name:'Original Mac',platform:'macos'});
 const input={deviceId:d.deviceId,action:'restore',requestKey:randomUUID(),password,confirm:true};
 function buy(plan='personal'){const o=b.createOrder(u,{planId:plan,requestKey:randomUUID()});b.sandboxPay(u,{orderId:o.id,confirmTest:true});return s.get('SELECT * FROM licenses WHERE order_id=?',o.id)}
 return {u,v,l,d,input,buy};
}
function setup(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-recovery-')),s=new Store(folder);let now=Date.now();const b=new Business(s,{clock:()=>now});t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});return {folder,s,b,...seed(s,b),advance:ms=>now+=ms}}
test('recovery without the lost installation ID rotates one device and retry preserves the new token',t=>{
 const x=setup(t),r=x.b.recoverDevice(x.u,x.input);assert.equal(r.deviceId,x.d.deviceId);assert.equal(r.installation,'forgotten-installation');assert.notEqual(r.deviceToken,x.d.deviceToken);assert.throws(()=>x.b.deviceAuth(x.d.deviceToken),/无效/);assert.equal(x.b.deviceAuth(r.deviceToken).device.id,r.deviceId);
 assert.equal(x.b.recoverDevice(x.u,x.input).deviceToken,r.deviceToken);assert.equal(x.s.get('SELECT COUNT(*) AS n FROM devices WHERE user_id=?',x.u.id).n,1);assert.equal(x.s.get("SELECT COUNT(*) AS n FROM audit WHERE action='device.restore'").n,1);
 const records=JSON.stringify(x.s.records('device-change',x.u.id)),audit=JSON.stringify(x.s.all('SELECT * FROM audit'));for(const text of [records,audit]){assert(!text.includes(r.deviceToken));assert(!text.includes(password))}
});
test('recovery requires identity confirmation, ownership and agreement without changing the old token',t=>{
 const x=setup(t);for(const patch of [{password:'incorrect'},{confirm:false},{action:'other'},{deviceId:'missing'}])assert.throws(()=>x.b.recoverDevice(x.u,{...x.input,...patch}));assert.throws(()=>x.b.recoverDevice(x.v,x.input),/无权/);x.s.run('DELETE FROM agreements WHERE user_id=?',x.u.id);assert.throws(()=>x.b.recoverDevice(x.u,x.input),/协议/);assert.equal(x.b.deviceAuth(x.d.deviceToken).device.id,x.d.deviceId);
});
test('switch preserves the previous computer restriction until an administrator approves transfer',t=>{
 const x=setup(t),l=x.buy(),r=x.b.recoverDevice(x.u,{...x.input,action:'switch',licenseId:l.id});assert.equal(x.b.deviceAuth(r.deviceToken).license.id,l.id);assert.throws(()=>x.b.deviceAuth(x.d.deviceToken),/无效/);
 assert.equal(x.s.get('SELECT state FROM licenses WHERE id=?',x.l.id).state,'active');assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',l.order_id).state,'paid');
 const activation={code:x.b.revealCode(x.u,x.l.id).code,installation:'new-trial-device',name:'Other',platform:'macos'};
 assert.throws(()=>x.b.activate(x.u,activation),/绑定另一台电脑/);
 const admin=x.b.createUser({email:'transfer-admin@example.test',password},'admin');x.b.transferDevice(admin,{licenseId:x.l.id,installation:activation.installation,password,reason:'approved fixture transfer'});assert(x.b.activate(x.u,activation).deviceToken);
});
test('full target, invalid target and expired license preserve the old binding transactionally',t=>{
 const x=setup(t),l=x.buy();x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'occupied',name:'Occupied',platform:'macos'});
 for(const licenseId of [l.id,'missing'])assert.throws(()=>x.b.recoverDevice(x.u,{...x.input,action:'switch',licenseId}));assert.equal(x.b.deviceAuth(x.d.deviceToken).license.id,x.l.id);assert.equal(x.s.records('device-change',x.u.id).length,0);
 const before=x.s.get('SELECT token_hash FROM devices WHERE id=?',x.d.deviceId).token_hash;x.advance(8*86400000);assert.throws(()=>x.b.recoverDevice(x.u,x.input),/到期/);assert.equal(x.s.get('SELECT token_hash FROM devices WHERE id=?',x.d.deviceId).token_hash,before);
});
test('a response lost across server restart is recoverable with the same request and current password',t=>{
 const x=setup(t),r=x.b.recoverDevice(x.u,x.input),second=new Store(x.folder);try{const reopened=new Business(second);assert.equal(reopened.recoverDevice(x.u,x.input).deviceToken,r.deviceToken)}finally{second.close()}
});
test('receipt reuse after revocation, rotation, expiry or clock rollback cannot resurrect credentials',t=>{
 for(const mode of ['revoke','rotate','expire','clock']){const x=setup(t),r=x.b.recoverDevice(x.u,x.input);if(mode==='revoke')x.b.unbind(x.u,r.deviceId);if(mode==='rotate')x.b.activate(x.u,{code:x.b.revealCode(x.u,x.l.id).code,installation:r.installation,name:'Again',platform:'macos'});if(mode==='expire')x.advance(300001);if(mode==='clock')x.advance(-1);assert.throws(()=>x.b.recoverDevice(x.u,x.input),/过期|撤销/)}
});
test('same request with changed target is rejected and reauthentication is rate limited',t=>{
 const x=setup(t);x.b.recoverDevice(x.u,x.input);assert.throws(()=>x.b.recoverDevice(x.u,{...x.input,action:'switch',licenseId:x.buy().id}),/不同操作/);
 for(let i=0;i<8;i++)assert.throws(()=>x.b.recoverDevice(x.u,{...x.input,password:'bad'}),/密码/);assert.throws(()=>x.b.recoverDevice(x.u,x.input),/次数/);
});
test('failed receipt persistence rolls back token rotation and audit',t=>{
 const x=setup(t),before=x.s.get('SELECT token_hash FROM devices WHERE id=?',x.d.deviceId).token_hash,record=x.s.record.bind(x.s);x.s.record=(kind,...args)=>{if(kind==='device-change')throw new Error('injected receipt failure');return record(kind,...args)};
 assert.throws(()=>x.b.recoverDevice(x.u,x.input),/injected/);assert.equal(x.s.get('SELECT token_hash FROM devices WHERE id=?',x.d.deviceId).token_hash,before);assert.equal(x.s.get("SELECT COUNT(*) AS n FROM audit WHERE action='device.restore'").n,0);assert(x.b.deviceAuth(x.d.deviceToken));
});
test('recovery HTTP route requires account session, rejects foreign origin and returns no-store',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-recovery-http-')),app=createServer({folder,port:0}),x=seed(app.store,app.business);
 t.after(async()=>{if(app.server.listening)await new Promise(resolve=>app.server.close(resolve));app.store.close();rmSync(folder,{recursive:true,force:true})});await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve)});
 const base='http://127.0.0.1:'+app.server.address().port,token=app.business.login({email:x.u.email,password}).token;
 const call=(bearer,origin)=>fetch(base+'/api/devices/recover',{method:'POST',headers:{'Content-Type':'application/json',...(bearer?{Authorization:'Bearer '+bearer}:{}),...(origin?{Origin:origin}:{})},body:JSON.stringify(x.input)});
 assert.equal((await call('')).status,401);assert.equal((await call(x.d.deviceToken)).status,401);assert.equal((await call(token,'https://example.invalid')).status,403);const response=await call(token);assert.equal(response.status,200);assert.equal(response.headers.get('cache-control'),'no-store');assert.equal((await response.json()).data.deviceId,x.d.deviceId);assert.equal((await fetch(base+'/device-binding.js')).status,200);
});
function bridge(native=true){
 const listeners=new Map(),local=new Map(),session=new Map(),posted=[];let timer;
 const storage=m=>({setItem:(k,v)=>m.set(k,v),removeItem:k=>m.delete(k)});
 const window={addEventListener:(k,v)=>listeners.set(k,v),removeEventListener:k=>listeners.delete(k),...(native?{webkit:{messageHandlers:{chengluBusiness:{postMessage:v=>posted.push(v)}}}}:{})};
 const context=vm.createContext({window,crypto:{randomUUID},localStorage:storage(local),sessionStorage:storage(session),setTimeout:fn=>{timer=fn;return 1},clearTimeout:()=>{timer=null},Error});vm.runInContext(readFileSync(new URL('../public/device-binding.js',import.meta.url),'utf8'),context);
 return {context,local,session,posted,reply:data=>listeners.get('chenglu-device-saved')?.({detail:data}),timeout:()=>timer?.(),listenerCount:()=>listeners.size};
}
test('native bridge stores identity only after matching success and never puts token in web session',async()=>{
 const x=bridge(),p=vm.runInContext("saveDeviceActivation({deviceToken:'test-secret'},'original')",x.context);assert.equal(x.local.size,0);x.reply({requestId:'other',ok:true});assert.equal(x.local.size,0);x.reply({requestId:x.posted[0].requestId,ok:true});await p;assert.equal(x.local.get('chenglu-test-install'),'original');assert.equal(x.session.size,0);assert.equal(x.listenerCount(),0);
});
test('native failure and missing acknowledgement preserve prior browser identity for retry',async()=>{
 for(const mode of ['error','timeout']){const x=bridge();x.local.set('chenglu-test-install','prior');const p=vm.runInContext("saveDeviceActivation({deviceToken:'new-secret'},'new')",x.context);if(mode==='error')x.reply({requestId:x.posted[0].requestId,ok:false,error:'Keychain denied'});else x.timeout();await assert.rejects(p);assert.equal(x.local.get('chenglu-test-install'),'prior');assert.equal(x.session.size,0);assert.equal(x.listenerCount(),0)}
});
test('standalone browser keeps only a session-scoped local test credential',async()=>{
 const x=bridge(false);await vm.runInContext("saveDeviceActivation({deviceToken:'local-test'},'original')",x.context);assert.equal(x.local.get('chenglu-test-install'),'original');assert.equal(JSON.parse(x.session.get('chenglu-device')).deviceToken,'local-test');
});
test('native readiness refusal ends the flow before a credential can be submitted',async()=>{
 const x=bridge();const p=vm.runInContext('prepareDeviceBinding()',x.context);assert.equal(x.posted[0].type,'deviceBindingReady');x.reply({requestId:x.posted[0].requestId,ok:false,error:'active connection'});await assert.rejects(p,/active connection/);assert.equal(x.posted.length,1);assert.equal(x.local.size,0);assert.equal(x.session.size,0);
});


test('same computer restores at most three times per rolling 30 days and retries do not consume quota',t=>{
 const x=setup(t),l=x.buy('personal');x.b.recoverDevice(x.u,{...x.input,action:'switch',licenseId:l.id});
 const input={...x.input,requestKey:randomUUID()};x.b.recoverDevice(x.u,input);x.b.recoverDevice(x.u,input);
 x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'forgotten-installation',name:'Mac',platform:'macos'});
 assert.throws(()=>x.b.recoverDevice(x.u,{...x.input,requestKey:randomUUID()}),/30天/);
 x.advance(30*86400000+1);assert(x.b.recoverDevice(x.u,{...x.input,requestKey:randomUUID()}).deviceToken);
});
test('native recovery checks installation before replay and admin transfer revokes the old machine',t=>{
 const x=setup(t),l=x.buy('personal'),installation='mac-'+ 'a'.repeat(64),other='mac-'+'b'.repeat(64),admin=x.b.createUser({email:'admin-transfer@example.test',password},'admin');
 const d=x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation,name:'Native',platform:'macos'}),input={...x.input,deviceId:d.deviceId,installation};
 const r=x.b.recoverDevice(x.u,input);assert.throws(()=>x.b.recoverDevice(x.u,{...input,installation:other}),/原电脑/);
 assert.throws(()=>x.b.transferDevice(x.u,{licenseId:l.id,installation:other,password,reason:'no rights'}),/管理员/);
 x.b.transferDevice(admin,{licenseId:l.id,installation:other,password,reason:'fixture reviewed'});
 assert.throws(()=>x.b.deviceAuth(r.deviceToken),/无效/);assert.throws(()=>x.b.recoverDevice(x.u,{...input,requestKey:randomUUID()}),/绑定已撤销/);
 assert.throws(()=>x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation,name:'Old',platform:'macos'}),/另一台电脑/);
 assert(x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:other,name:'New',platform:'macos'}).deviceToken);
});
test('renewal carries an established machine restriction even if the device was unbound',t=>{
 const x=setup(t),l=x.buy('bundle'),d=x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'renewal-machine',name:'Renewal',platform:'macos'}),next=x.buy('bundle');
 x.b.unbind(x.u,d.deviceId);x.advance(30*86400000);x.b.reconcileRenewals(x.u.id);
 assert.equal(x.s.recordByID('license-machine',next.id).data.installation,'renewal-machine');
 assert.throws(()=>x.b.activate(x.u,{code:x.b.revealCode(x.u,next.id).code,installation:'different-machine',name:'Other',platform:'macos'}),/另一台电脑/);
 assert(x.b.activate(x.u,{code:x.b.revealCode(x.u,next.id).code,installation:'renewal-machine',name:'Same',platform:'macos'}).deviceToken);
});
test('upgrade inherits binding before moving devices and preserves the old perpetual binding',t=>{
 const x=setup(t),l=x.buy('personal'),d=x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'upgrade-machine',name:'Upgrade',platform:'macos'});
 const q=x.b.commerce.upgradeQuote(x.u,{sourceLicenseId:l.id,planId:'bundle'}),o=x.b.commerce.createUpgrade(x.u,{quoteId:q.id,requestKey:randomUUID(),confirmTest:true});x.b.sandboxPay(x.u,{orderId:o.id,confirmTest:true});
 const next=x.s.get('SELECT * FROM licenses WHERE order_id=?',o.id);assert.equal(x.b.deviceAuth(d.deviceToken).license.id,next.id);
 for(const id of [l.id,next.id])assert.equal(x.s.recordByID('license-machine',id).data.installation,'upgrade-machine');
 x.b.unbind(x.u,d.deviceId);assert.throws(()=>x.b.activate(x.u,{code:x.b.revealCode(x.u,next.id).code,installation:'other-machine',name:'Other',platform:'macos'}),/另一台电脑/);
});
test('legacy device rows retain machine identity on restart and do not permit another installation',t=>{
 const x=setup(t);x.s.run("DELETE FROM records WHERE kind='license-machine'");const reopened=new Business(x.s);
 assert.equal(x.s.recordByID('license-machine',x.l.id).data.installation,'forgotten-installation');reopened.unbind(x.u,x.d.deviceId);
 assert.throws(()=>reopened.activate(x.u,{code:reopened.revealCode(x.u,x.l.id).code,installation:'new-machine',name:'Other',platform:'macos'}),/另一台电脑/);
});

test('approved transfer carries through queued renewals without restoring the old computer',t=>{
 const x=setup(t),l=x.buy('bundle'),next=x.buy('bundle'),admin=x.b.createUser({email:'renewal-admin@example.test',password},'admin');
 x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'old-renewal-machine',name:'Old',platform:'macos'});
 x.b.transferDevice(admin,{licenseId:l.id,installation:'new-renewal-machine',password,reason:'fixture'});
 const d=x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'new-renewal-machine',name:'New',platform:'macos'});
 x.advance(30*86400000);assert.equal(x.b.deviceAuth(d.deviceToken).license.id,next.id);assert.equal(x.s.recordByID('license-machine',next.id).data.installation,'new-renewal-machine');
});

test('activation cannot claim a renewal on another machine before renewal reconciliation',t=>{
 const x=setup(t),l=x.buy('bundle'),next=x.buy('bundle');
 x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'late-bound-machine',name:'Late',platform:'macos'});x.advance(30*86400000);
 assert.throws(()=>x.b.activate(x.u,{code:x.b.revealCode(x.u,next.id).code,installation:'new-machine',name:'New',platform:'macos'}),/另一台电脑/);
});
test('first activation after upgrade reserves the retained unactivated software license',t=>{
 const x=setup(t),l=x.buy('personal'),q=x.b.commerce.upgradeQuote(x.u,{sourceLicenseId:l.id,planId:'bundle'}),o=x.b.commerce.createUpgrade(x.u,{quoteId:q.id,requestKey:randomUUID(),confirmTest:true});x.b.sandboxPay(x.u,{orderId:o.id,confirmTest:true});
 const next=x.s.get('SELECT * FROM licenses WHERE order_id=?',o.id);x.b.activate(x.u,{code:x.b.revealCode(x.u,next.id).code,installation:'first-upgrade-machine',name:'New',platform:'macos'});
 assert.throws(()=>x.b.activate(x.u,{code:x.b.revealCode(x.u,l.id).code,installation:'second-machine',name:'Second',platform:'macos'}),/另一台电脑/);
});
