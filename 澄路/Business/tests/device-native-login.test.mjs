import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import {createServer} from '../src/server.mjs';
import {allowsMagicLink} from '../src/claude-handoff.mjs';
const password='Native-fixture-password-42';
async function setup(t,inviteEnabled=false){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-native-login-')),app=createServer({folder,port:0});await new Promise(r=>app.server.listen(0,'127.0.0.1',r));
 t.after(async()=>{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const b=app.business,s=app.store,admin=b.createUser({email:randomUUID()+'@example.test',password},'admin'),u=b.createUser({email:randomUUID()+'@example.test',password});b.accept(u,{version:b.agreement,accepted:true});
 const a=b.inventory(admin,{kind:'claude-session',label:'Native fixture',email:'native@example.test',sessionKey:'synthetic-session-key-never-send-42',testOnly:true,inviteEnabled});
 const o=b.createOrder(u,{planId:'bundle',requestKey:randomUUID()});b.sandboxPay(u,{orderId:o.id,confirmTest:true});const l=s.get('SELECT * FROM licenses WHERE order_id=?',o.id);b.assignAccount(admin,{licenseId:l.id,inventoryId:a.id});
 const d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'native-fixture',name:'Fixture',platform:'macos'}),adminToken=b.login({email:admin.email,password}).token;
 const base='http://127.0.0.1:'+app.server.address().port;
 const call=async(path,body,token=d.deviceToken)=>{const r=await fetch(base+'/api'+path,{method:body?'POST':'GET',headers:{Authorization:'Bearer '+token,...(body?{'Content-Type':'application/json'}:{})},body:body?JSON.stringify(body):undefined});return {status:r.status,value:await r.json(),headers:r.headers}};
 return {app,b,s,admin,u,a,o,l,d,base,call,adminToken};
}
test('strict magic URLs reject ambiguous authority, unrelated paths and controls',()=>{
 for(const x of ['https://claude.ai/magic-link#x','https://claude.ai/join/team'])assert.equal(allowsMagicLink(x),true);
 for(const x of ['https://claude.ai:443/magic-link','https://claude.ai/login','https://u@claude.ai/join','https://claude.ai/magic-link%0a','https://evil.test/join','https://claude.ai/magic-linkx'])assert.equal(allowsMagicLink(x),false,x);
});
test('bound device lists safe cards and completes simulated native receipt without password',async t=>{
 const x=await setup(t),list=await x.call('/device/ai-accounts');assert.equal(list.status,200,JSON.stringify(list.value));assert.deepEqual(Object.keys(list.value.data.accounts[0]).sort(),['id','label','email','tier','state','expiresAt','hasInvite','loginMode'].sort());assert.ok(!JSON.stringify(list).includes('synthetic-session'));
 const start=await x.call('/device/ai-accounts/login/start',{accountId:x.a.id,kind:'login'});assert.equal(start.status,200,JSON.stringify(start.value));const requestId=start.value.data.requestId;
 assert.equal((await x.call('/device/ai-accounts/login/poll',{requestId})).value.data.state,'waiting');
 assert.equal((await x.call('/admin/claude-links/simulate',{id:requestId,confirmTest:true},x.adminToken)).status,200);
 const poll=await x.call('/device/ai-accounts/login/poll',{requestId});assert.equal(poll.value.data.state,'simulated');assert.equal(poll.value.data.url,undefined);assert.equal((await x.call('/device/ai-accounts/login/poll',{requestId})).value.data.state,'ended');assert.equal(poll.headers.get('cache-control'),'no-store');
});
test('cancel, replacement request and refund invalidate native waits',async t=>{
 const x=await setup(t),start=async()=>{const r=await x.call('/device/ai-accounts/login/start',{accountId:x.a.id,kind:'login'});assert.equal(r.status,200,JSON.stringify(r.value));return r.value.data.requestId};
 const old=await start(),next=await start();assert.equal((await x.call('/device/ai-accounts/login/poll',{requestId:old})).value.data.state,'ended');
 assert.equal((await x.call('/device/ai-accounts/login/cancel',{requestId:next})).value.data.state,'ended');assert.equal((await x.call('/device/ai-accounts/login/poll',{requestId:next})).value.data.state,'ended');
 const id=await start();x.s.record('refund',randomUUID(),x.u.id,{orderId:x.o.id,state:'pending'});assert.equal((await x.call('/device/ai-accounts/login/poll',{requestId:id})).status,403);
});
test('sandbox ticket is single-use, bounded and revoked with device',async t=>{
 const x=await setup(t);assert.equal((await x.call('/device/web-login',{target:'https://evil.test'})).status,400);
 const r=await x.call('/device/web-login',{target:'tickets'});assert.equal(r.status,200,JSON.stringify(r.value));const ticket=new URL(r.value.data.url).hash.slice('#ticket='.length);
 assert.equal((await fetch(x.base+'/device-login.html')).status,200);
 const first=await x.call('/device-web-login/consume',{ticket},'');assert.equal(first.status,200);assert.equal(first.value.data.target,'tickets');assert.equal((await x.call('/device-web-login/consume',{ticket},'')).status,403);
 const second=await x.call('/device/web-login',{target:'orders'}),t2=new URL(second.value.data.url).hash.slice('#ticket='.length);x.s.run('UPDATE devices SET revoked=1 WHERE id=?',x.d.deviceId);assert.equal((await x.call('/device-web-login/consume',{ticket:t2},'')).status,403);
});

test('replacement retains a safe gray card without old credentials',async t=>{
 const x=await setup(t),next=x.b.inventory(x.admin,{kind:'claude-session',label:'Replacement',email:'replacement@example.test',sessionKey:'synthetic-replacement-key-42',testOnly:true});
 x.b.replaceAccount(x.admin,{accountId:x.a.id,inventoryId:next.id,reason:'Fixture replacement'});
 const list=await x.call('/device/ai-accounts');assert.equal(list.status,200);assert.equal(list.value.data.accounts.length,2);assert.equal(list.value.data.accounts.find(a=>a.id===x.a.id).state,'revoked');
 assert.equal((await x.call('/device/ai-accounts/login/start',{accountId:x.a.id,kind:'login'})).status,403);assert.ok(!JSON.stringify(list.value).includes('synthetic-'));
});

test('team-capable account exposes native invite action and completes simulated invitation',async t=>{
 const x=await setup(t,true);let accounts=(await x.call('/device/ai-accounts')).value.data.accounts;assert.equal(accounts[0].hasInvite,true);
 const start=await x.call('/device/ai-accounts/login/start',{accountId:x.a.id,kind:'invite'});assert.equal(start.status,200);const requestId=start.value.data.requestId;
 await x.call('/admin/claude-links/simulate',{id:requestId,confirmTest:true},x.adminToken);
 assert.equal((await x.call('/device/ai-accounts/login/poll',{requestId})).value.data.state,'simulated');
 assert.equal((await x.call('/admin/claude-credentials',{accountId:x.a.id,password,sessionKey:'synthetic-rotated-session-key-42'},x.adminToken)).status,200);
 accounts=(await x.call('/device/ai-accounts')).value.data.accounts;assert.equal(accounts[0].hasInvite,true);assert.ok(!JSON.stringify(accounts).includes('sessionKey'));
});
