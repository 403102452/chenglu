import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import {createServer} from '../src/server.mjs';
const pw='Automatic-fixture-password-only';
async function setup(t){
 let state='protected',mail={};const folder=mkdtempSync(join(tmpdir(),'auto-claude-'));
 const app=createServer({folder,port:0,protection:async()=>{const d=Date.now()/1000-978307200;return {phase:state,mode:'protected',owner:process.getuid(),firewallLoaded:true,ipv6Blocked:true,dnsApplied:true,networkConflicts:[],networkConflictCheckedAt:d,checkedAt:d,exitIPv4:'8.8.4.4',generation:'e2836d2a-f19b-4ac1-9ff6-30ec7af531de'}},automaticLoginOptions:{configured:()=>true,readMail:async(email,since)=>({email,...mail})}});
 await new Promise(r=>app.server.listen(0,'127.0.0.1',r));t.after(async()=>{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const b=app.business,s=app.store,a=b.createUser({email:randomUUID()+'@example.test',password:pw},'admin'),u=b.createUser({email:randomUUID()+'@example.test',password:pw});b.accept(u,{version:b.agreement,accepted:true});
 const stock=b.inventory(a,{label:'Owned Free account',email:'owned@example.test',kind:'claude-session',loginMode:'gmail_automatic',testOnly:true});
 const order=b.createOrder(u,{planId:'bundle',requestKey:randomUUID()});b.sandboxPay(u,{orderId:order.id,confirmTest:true});const l=s.get('SELECT * FROM licenses WHERE order_id=?',order.id);b.assignAccount(a,{licenseId:l.id,inventoryId:stock.id});
 const device=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'automatic-test',name:'Test',platform:'macos'}),base='http://127.0.0.1:'+app.server.address().port;
 const call=async(path,body,token=device.deviceToken,headers={})=>{const r=await fetch(base+'/api'+path,{method:body?'POST':'GET',headers:{Authorization:'Bearer '+token,...(body?{'Content-Type':'application/json'}:{}),...headers},body:body?JSON.stringify(body):undefined});return {status:r.status,body:await r.json()}};
 const start=async()=>call('/device/ai-accounts/launch',{accountId:stock.id});
 const claim=async()=>{const r=await start();assert.equal(r.status,200,JSON.stringify(r));const c=await call('/client/account-login/claim',{ticket:r.body.data.ticket},'');assert.equal(c.status,200,JSON.stringify(c));return c.body.access_token};
 return {b,s,a,u,stock,device,call,start,claim,setState:v=>state=v,setMail:v=>mail=v};
}
test('free assigned account can claim one-use native login without any session key',async t=>{
 const x=await setup(t),cards=await x.call('/device/ai-accounts');assert.equal(cards.body.data.accounts[0].tier,'Free');assert.equal(cards.body.data.accounts[0].loginMode,'gmail_automatic');
 assert.equal(x.s.decrypt(x.s.get('SELECT secret FROM inventory WHERE id=?',x.stock.id).secret).sessionKey,undefined);
 const r=await x.start(),claim=await x.call('/client/account-login/claim',{ticket:r.body.data.ticket},'');assert.equal(claim.status,200);assert.equal(claim.body.email_login,true);assert.equal(claim.body.session_key,'');assert.equal(claim.body.email,'owned@example.test');
 assert.equal((await x.call('/client/account-login/claim',{ticket:r.body.data.ticket},'')).status,403);
});
test('only fresh matching official mail is returned to native window',async t=>{
 const x=await setup(t),token=await x.claim(),now=Math.floor(Date.now()/1000);x.setMail({code:'123456',received_at:now,display_until:now+60});
 const r=await x.call('/client/account-login/mail',{},token);assert.equal(r.status,200);assert.equal(r.body.code,'123456');assert.equal(r.body.email,'owned@example.test');assert.equal((await x.call('/client/account-login/mail',{},token)).status,429);
 assert.equal((await x.call('/client/account-login/report',{state:'ready',verified_email:'wrong@example.test'},token)).status,403);
 assert.equal((await x.call('/client/account-login/report',{state:'ready',verified_email:'owned@example.test'},token)).status,200);
 assert.equal((await x.call('/client/account-login/mail',{},token)).status,409);
});
test('server retrieves an official link for the bound device without a client mailbox session',async t=>{
 const x=await setup(t),token=await x.claim(),now=Math.floor(Date.now()/1000);
 x.setMail({code:null,login_url:'https://claude.ai/magic-link?token=fixture',received_at:now,display_until:now+60});
 const r=await x.call('/client/account-login/mail',{},token);
 assert.equal(r.status,200);assert.equal(r.body.email,'owned@example.test');
 assert.equal(r.body.login_url,'https://claude.ai/magic-link?token=fixture');
 assert.ok(r.body.display_until>now);assert.equal(r.body.password,undefined);assert.equal(r.body.sessionKey,undefined);
});
for(const variant of ['foreign','stale','untrusted-link'])test(variant+' mail is rejected',async t=>{
 const x=await setup(t),token=await x.claim(),now=Math.floor(Date.now()/1000);x.setMail({code:'123456',received_at:now,display_until:now+60,...(variant==='foreign'?{email:'other@example.test'}:variant==='stale'?{received_at:now-3600}:{code:null,login_url:'https://evil.example/login?x=1'})});assert.equal((await x.call('/client/account-login/mail',{},token)).status,403);
});
test('revocation, protection loss and replacement invalidate outstanding grants',async t=>{
 const x=await setup(t),first=await x.claim(),second=await x.claim();assert.equal((await x.call('/client/account-login/status',{},first)).status,403);
 x.setState('paused');assert.equal((await x.call('/client/account-login/status',{},second)).status,403);x.setState('protected');
 x.s.run('UPDATE devices SET revoked=1 WHERE id=?',x.device.deviceId);assert.equal((await x.call('/client/account-login/status',{},second)).status,403);
});
test('browser-origin and wrong device tokens cannot launch or claim',async t=>{
 const x=await setup(t);assert.equal((await x.call('/device/ai-accounts/launch',{accountId:x.stock.id},'wrong')).status,401);
 assert.equal((await x.call('/client/account-login/claim',{ticket:'x'.repeat(43)},'',{'Origin':'http://localhost'})).status,403);
 assert.equal((await x.call('/device/ai-accounts/login/start',{accountId:x.stock.id,kind:'login'})).status,409);
 assert.throws(()=>x.b.inventory(x.a,{label:'Invalid',email:'other@example.test',kind:'claude-session',loginMode:'gmail_automatic',sessionKey:'pretend-secret',testOnly:true}));
});
