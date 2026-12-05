import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {AccountSecrets,protectedGeneration,readNativeProtection} from '../src/account-secrets.mjs';
import {totp,decodeBase32} from '../src/totp.mjs';
import {createServer} from '../src/server.mjs';
const password='Account-secrets-fixture-password-42',seed='GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
const protectedState=now=>({phase:'protected',mode:'protected',owner:process.getuid(),firewallLoaded:true,ipv6Blocked:true,dnsApplied:true,exitIPv4:'203.0.113.1',generation:'12345678-1234-4234-8234-123456789012',networkConflicts:[],networkConflictCheckedAt:now/1000-978307200,checkedAt:now/1000-978307200});
function seedBusiness(s,b){const u=b.createUser({email:'secrets@example.test',password}),v=b.createUser({email:'stranger@example.test',password}),admin=s.get("SELECT * FROM users WHERE role='admin'");b.accept(u,{version:b.agreement,accepted:true});
 const stock=b.inventory(admin,{label:'Secrets test fixture',username:'fixture-user',password:'fixture-password',auxEmail:'aux@example.test',auxPassword:'fixture-aux-password',totpSecret:seed,testOnly:true});const order=b.createOrder(u,{planId:'bundle',requestKey:randomUUID()});b.sandboxPay(u,{orderId:order.id,confirmTest:true});const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id);
 const bearer=b.login({email:u.email,password}).token,foreign=b.login({email:v.email,password}).token;
 return {u,v,admin,stock,order,license,bearer,foreign,input:{accountId:stock.id,password}};
}
function setup(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-account-secrets-')),s=new Store(folder);let now=Date.now(),tick=0,status=protectedState(now);const b=new Business(s,{clock:()=>now}),x=seedBusiness(s,b),secrets=new AccountSecrets(b,{protection:async()=>status,monotonic:()=>tick});t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});return {folder,s,b,...x,secrets,now:()=>now,setStatus:change=>{status={...status,...change}},advance:ms=>{now+=ms;tick+=ms;status.networkConflictCheckedAt=status.checkedAt=now/1000-978307200},monotonic:ms=>tick+=ms,rewind:ms=>now-=ms,refresh:view=>secrets.refresh(x.bearer,{accountId:x.stock.id,viewToken:view.viewToken})}}
function base32(text){let bits=0,n=0,out='';for(const byte of Buffer.from(text)){n=(n<<8)|byte;bits+=8;while(bits>=5){bits-=5;out+='ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'[(n>>>bits)&31]}}if(bits)out+='ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'[(n<<(5-bits))&31];return out}
test('TOTP matches all 18 RFC 6238 Appendix B vectors and six-digit period boundaries',()=>{
 const times=[59,1111111109,1111111111,1234567890,2000000000,20000000000],expected={sha1:['94287082','07081804','14050471','89005924','69279037','65353130'],sha256:['46119246','68084774','67062674','91819424','90698825','77737706'],sha512:['90693936','25091201','99943326','93441116','38618901','47863826']};
 for(const [algorithm,codes] of Object.entries(expected)){const length={sha1:20,sha256:32,sha512:64}[algorithm],key=base32('1234567890'.repeat(7).slice(0,length));times.forEach((time,i)=>assert.equal(totp(key,time*1000,{algorithm,digits:8}).code,codes[i]))}
 assert.equal(totp(seed,59000).code,'287082');assert.equal(totp(seed,59999).expiresAt,60000);assert.equal(totp(seed,60000).expiresAt,90000);assert.notEqual(totp(seed,59999).code,totp(seed,60000).code);
});
test('invalid seeds, short keys and invalid TOTP parameters are rejected',()=>{for(const key of ['',null,'ABC','JBSWY3DPEHPK3PXP','0'.repeat(32),'A'.repeat(129),seed+'B'])assert.throws(()=>decodeBase32(key));for(const now of [-1,NaN,Infinity,1.5])assert.throws(()=>totp(seed,now));assert.throws(()=>totp(seed,1000,{algorithm:'md5'}));assert.equal(decodeBase32(seed.toLowerCase()).length,20)});
test('disclosure requires fresh identity, returns code without seed, and refresh does not repeat password or reveal audit',async t=>{
 const x=setup(t);await assert.rejects(()=>x.secrets.reveal(x.bearer,{accountId:x.stock.id}),/密码/);await assert.rejects(()=>x.secrets.reveal(x.bearer,{...x.input,password:'wrong'}),/密码/);
 const view=await x.secrets.reveal(x.bearer,x.input);assert.equal(view.password,'fixture-password');assert.equal(view.auxPassword,'fixture-aux-password');assert.match(view.otp.code,/^\d{6}$/);assert(!JSON.stringify(view).includes(seed));x.advance(30000);
 const update=await x.refresh(view);assert.equal(update.password,undefined);assert.equal(update.viewToken,undefined);assert.equal(update.otp.code,totp(seed,x.now()).code);assert.equal(x.s.get("SELECT COUNT(*) AS n FROM audit WHERE action='account.reveal'").n,1);
});
test('wrong identity checks are bounded and recover after the cooldown',async t=>{const x=setup(t);for(let i=0;i<8;i++)await assert.rejects(()=>x.secrets.reveal(x.bearer,{...x.input,password:'wrong'}),/密码/);await assert.rejects(()=>x.secrets.reveal(x.bearer,x.input),/15分钟/);x.advance(900001);assert((await x.secrets.reveal(x.bearer,x.input)).viewToken)});
test('grants are scoped to owner and login session, hidden and superseded views cannot refresh',async t=>{
 const x=setup(t);await assert.rejects(()=>x.secrets.reveal(x.foreign,x.input),/无权/);const first=await x.secrets.reveal(x.bearer,x.input),secondSession=x.b.login({email:x.u.email,password}).token;
 await assert.rejects(()=>x.secrets.refresh(secondSession,{accountId:x.stock.id,viewToken:first.viewToken}),/过期/);const second=await x.secrets.reveal(x.bearer,x.input);await assert.rejects(()=>x.refresh(first),/过期/);
 x.secrets.hide(x.foreign,{viewToken:second.viewToken});assert((await x.refresh(second)).otp);x.secrets.hide(x.bearer,{viewToken:second.viewToken});await assert.rejects(()=>x.refresh(second),/过期/);
});
test('paused, absent, stale, future, foreign-owner and incomplete protection are rejected',async t=>{
 const x=setup(t),good=protectedState(x.now());for(const change of [{phase:'paused'},{mode:'wifi-login'},{owner:process.getuid()+1},{firewallLoaded:false},{ipv6Blocked:false},{dnsApplied:false},{checkedAt:good.checkedAt-91},{checkedAt:good.checkedAt+6},{exitIPv4:'::1'},{generation:''}])assert.throws(()=>protectedGeneration({...good,...change},x.now()));
 const view=await x.secrets.reveal(x.bearer,x.input);x.setStatus({phase:'paused'});await assert.rejects(()=>x.refresh(view),/防护/);x.setStatus({phase:'protected'});await assert.rejects(()=>x.refresh(view),/过期/);
 await assert.rejects(()=>readNativeProtection()); // source checkout has no packaged sibling CLI: fail closed, no fallback.
});
test('generation changes, clock rollback, elapsed time and process restart invalidate grants',async t=>{
 for(const change of ['generation','rollback','elapsed','expiry','restart']){const x=setup(t),view=await x.secrets.reveal(x.bearer,x.input);if(change==='generation')x.setStatus({generation:randomUUID()});if(change==='rollback')x.rewind(2000);if(change==='elapsed')x.monotonic(300001);if(change==='expiry')x.advance(300001);
 if(change==='restart'){const reopened=new AccountSecrets(x.b,{protection:async()=>protectedState(x.now())});await assert.rejects(()=>reopened.refresh(x.bearer,{accountId:x.stock.id,viewToken:view.viewToken}));}else await assert.rejects(()=>x.refresh(view));}
});
test('refund, replacement, suspension, logout and password change stop an already open disclosure',async t=>{
 for(const change of ['refund','replace','suspend','logout','password','expire']){const x=setup(t),view=await x.secrets.reveal(x.bearer,x.input);
  if(change==='refund'){const r=x.b.requestRefund(x.u,{orderId:x.order.id,reason:'fixture refund'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture refund'})}
  if(change==='replace'){const stock=x.b.inventory(x.admin,{label:'replacement',username:'new-user',password:'new-password',testOnly:true});x.b.replaceAccount(x.admin,{accountId:x.stock.id,inventoryId:stock.id,reason:'fixture replacement'})}
  if(change==='suspend')x.b.setUser(x.admin,{userId:x.u.id,disabled:true});if(change==='logout')x.b.logout(x.bearer);if(change==='password')x.b.changePassword(x.b.auth(x.bearer),{current:password,password:'Changed-fixture-password-42'});if(change==='expire')x.s.run('UPDATE licenses SET expires=? WHERE id=?',x.now(),x.license.id);
  await assert.rejects(()=>x.refresh(view),change);
 }
});
test('entitlement is rechecked after native protection returns, including racing logout',async t=>{const x=setup(t);x.secrets.protection=async()=>{x.b.logout(x.bearer);return protectedState(x.now())};await assert.rejects(()=>x.secrets.reveal(x.bearer,x.input),/失效/);assert.equal(x.secrets.grants.size,0)});
test('seeds and auxiliary credentials are encrypted and excluded from lists and audit; stock without OTP remains usable',async t=>{
 const x=setup(t);assert.throws(()=>x.b.inventory(x.admin,{label:'invalid',username:'u',password:'p',totpSecret:'short',testOnly:true}),/密钥/);
 const record=x.s.get('SELECT secret FROM inventory WHERE id=?',x.stock.id);assert(!record.secret.includes(seed));const clear=x.s.decrypt(record.secret);assert.equal(clear.totpSecret,seed);
 await x.secrets.reveal(x.bearer,x.input);const publicData=JSON.stringify([x.b.accounts(x.u),x.b.adminData(x.admin)]);for(const value of [seed,'fixture-password','fixture-aux-password'])assert(!publicData.includes(value));
 const replacement=x.b.inventory(x.admin,{label:'no OTP',username:'no-otp',password:'no-otp-password',testOnly:true});x.b.replaceAccount(x.admin,{accountId:x.stock.id,inventoryId:replacement.id,reason:'fixture'});assert.equal((await x.secrets.reveal(x.bearer,{accountId:replacement.id,password})).otp,null);
});
test('HTTP secret endpoints enforce identity, no-store, same origin, pause and explicit hiding',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-secrets-http-'));let paused=false;const app=createServer({folder,port:0,protection:async()=>({...protectedState(Date.now()),phase:paused?'paused':'protected'})}),x=seedBusiness(app.store,app.business);
 t.after(async()=>{if(app.server.listening)await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});await new Promise((r,j)=>{app.server.once('error',j);app.server.listen(0,'127.0.0.1',r)});
 const url='http://127.0.0.1:'+app.server.address().port,post=(path,body,bearer=x.bearer,origin)=>fetch(url+'/api'+path,{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+bearer,...(origin?{Origin:origin}:{})},body:JSON.stringify(body)});
 assert.equal((await post('/accounts/reveal',x.input,'bad')).status,401);assert.equal((await post('/accounts/reveal',{accountId:x.stock.id})).status,403);assert.equal((await post('/accounts/reveal',x.input,x.foreign)).status,403);assert.equal((await post('/accounts/reveal',x.input,x.bearer,'https://foreign.test')).status,403);
 const response=await post('/accounts/reveal',x.input);assert.equal(response.status,200);assert.equal(response.headers.get('cache-control'),'no-store');const view=(await response.json()).data,input={accountId:x.stock.id,viewToken:view.viewToken};assert.equal((await post('/accounts/secrets/refresh',input)).status,200);paused=true;assert.equal((await post('/accounts/secrets/refresh',input)).status,403);paused=false;assert.equal((await post('/accounts/secrets/refresh',input)).status,403);
 const second=(await (await post('/accounts/reveal',x.input)).json()).data;await post('/accounts/secrets/hide',{viewToken:second.viewToken});assert.equal((await post('/accounts/secrets/refresh',{accountId:x.stock.id,viewToken:second.viewToken})).status,403);
 assert.equal((await fetch(url+'/account-secrets.js')).status,200);
});

test('VPN conflict, missing or stale scan blocks credentials and invalidates active grants',async t=>{
 for(const change of [{networkConflicts:['VPN active']},{networkConflicts:null},{networkConflictCheckedAt:undefined},{networkConflictCheckedAt:0}]){
  const x=setup(t),view=await x.secrets.reveal(x.bearer,x.input);x.setStatus(change);
  await assert.rejects(()=>x.refresh(view));await assert.rejects(()=>x.secrets.reveal(x.bearer,x.input));
  x.setStatus(protectedState(x.now()));await assert.rejects(()=>x.refresh(view));
 }
});
