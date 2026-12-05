import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {AccountSecrets} from '../src/account-secrets.mjs';
import {ClaudeHandoff,officialLoginURL} from '../src/claude-handoff.mjs';
import {VPSProvisioning} from '../src/vps-provisioning.mjs';
import {evaluateReputation} from '../src/reputation.mjs';
import {createServer} from '../src/server.mjs';
const password='Delivery-local-fixture-password-42',key='sk-ant-test-fixture-session-only-42';
function status(now){return {phase:'protected',mode:'protected',owner:process.getuid(),firewallLoaded:true,ipv6Blocked:true,dnsApplied:true,networkConflicts:[],networkConflictCheckedAt:now/1000-978307200,checkedAt:now/1000-978307200,exitIPv4:'8.8.4.4',generation:'e2836d2a-f19b-4ac1-9ff6-30ec7af531de'}}
function seed(s,b){
 const admin=b.createUser({email:randomUUID()+'@example.test',password},'admin'),u=b.createUser({email:randomUUID()+'@example.test',password}),v=b.createUser({email:randomUUID()+'@example.test',password});b.accept(u,{version:b.agreement,accepted:true});
 const stock=b.inventory(admin,{kind:'claude-session',label:'Claude fixture',email:'claude@example.test',sessionKey:key,testOnly:true}),order=b.createOrder(u,{planId:'bundle',requestKey:randomUUID()});b.sandboxPay(u,{orderId:order.id,confirmTest:true});const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id);
 assert.equal(s.get('SELECT state FROM inventory WHERE id=?',stock.id).state,'available');b.assignAccount(admin,{licenseId:license.id,inventoryId:stock.id});
 const device=b.activate(u,{code:b.revealCode(u,license.id).code,installation:'delivery-fixture-machine',name:'Fixture Mac',platform:'macos'});
 const token=b.login({email:u.email,password}).token,adminToken=b.login({email:admin.email,password}).token;
 return {admin,u,v,stock,order,license,device,token,adminToken};
}
function setup(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-delivery-')),s=new Store(folder);let now=Date.now(),paused=false;const b=new Business(s,{clock:()=>now}),x=seed(s,b),secrets=new AccountSecrets(b,{protection:async()=>({...status(now),phase:paused?'paused':'protected'})}),handoff=new ClaudeHandoff(b,secrets,{deviceID:()=>x.device.deviceId}),vps=new VPSProvisioning(b);t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});return {...x,s,b,secrets,handoff,vps,advance:n=>now+=n,pause:()=>paused=true}}
function supply(x,row,url='https://claude.ai/magic-link?token=fixture-only'){return x.handoff.supply(x.admin,{id:row.id,url,password,validMinutes:5,fromOfficialEmail:true})}
test('Claude stock waits for manual paid assignment and discloses only email/session key, encrypted at rest',async t=>{
 const x=setup(t),view=await x.secrets.reveal(x.token,{accountId:x.stock.id,password});assert.equal(view.email,'claude@example.test');assert.equal(view.sessionKey,key);for(const f of ['password','username','auxPassword','auxEmail'])assert.equal(view[f],undefined);
 const publicData=JSON.stringify([x.b.accounts(x.u),x.b.adminData(x.admin)]);assert(!publicData.includes(key));assert(!x.s.get('SELECT secret FROM inventory WHERE id=?',x.stock.id).secret.includes(key));
 assert.throws(()=>x.b.inventory(x.admin,{kind:'claude-session',label:'bad',email:'x@example.test',sessionKey:key,password:'not-accepted',testOnly:true}));
 x.pause();await assert.rejects(()=>x.secrets.reveal(x.token,{accountId:x.stock.id,password}),/防护/);
});
test('only exact official HTTPS login origins accepted; no userinfo, alternate port or lookalikes',()=>{
 for(const url of ['http://claude.ai/login','https://claude.ai.evil.test/login','javascript:alert(1)','https://claude.ai@evil.test','https://user@claude.ai/login','https://claude.ai:444/login','claude://claude.ai/new'])assert.throws(()=>officialLoginURL(url));assert.equal(officialLoginURL('https://claude.ai/login?code=fixture'),'https://claude.ai/login?code=fixture');
});
test('email links are requested idempotently, supplied encrypted and delivered once without claiming login',async t=>{
 const x=setup(t),r=await x.handoff.request(x.u,{accountId:x.stock.id});assert.equal((await x.handoff.request(x.u,{accountId:x.stock.id})).id,r.id);await assert.rejects(()=>x.handoff.request(x.v,{accountId:x.stock.id}));
 supply(x,r);assert(!JSON.stringify(x.handoff.list(x.u)).includes('fixture-only'));const opened=await x.handoff.open(x.token,{accountId:x.stock.id,id:r.id,target:'email-link',password});assert.match(opened.url,/token=fixture-only/);assert.equal(opened.loginVerified,false);assert.equal(x.s.recordByID('claude-handoff',r.id).data.secret,null);
 await assert.rejects(()=>x.handoff.open(x.token,{accountId:x.stock.id,id:r.id,target:'email-link',password}),/已使用/);assert(!JSON.stringify(x.b.adminData(x.admin)).includes('token=fixture-only'));
});
test('link creation requires admin reauthentication, official mail attestation, bounded validity and excludes session key URLs',async t=>{
 const x=setup(t),r=await x.handoff.request(x.u,{accountId:x.stock.id}),input={id:r.id,url:'https://claude.ai/magic-link?x=fixture',password,validMinutes:5,fromOfficialEmail:true};
 assert.throws(()=>x.handoff.supply(x.u,input));assert.throws(()=>x.handoff.supply(x.admin,{...input,password:'wrong'}));assert.throws(()=>x.handoff.supply(x.admin,{...input,fromOfficialEmail:false}));assert.throws(()=>x.handoff.supply(x.admin,{...input,validMinutes:11}));assert.throws(()=>x.handoff.supply(x.admin,{...input,url:'https://claude.ai/login?sessionKey='+key}));assert.throws(()=>x.handoff.supply(x.admin,{...input,url:'https://claude.ai/login?x=%ZZ'}));
});
test('expired, cancelled, replaced, refunded and suspended links cannot be opened',async t=>{
 for(const change of ['expired','cancel','replace','refund','suspend']){
  const x=setup(t),r=await x.handoff.request(x.u,{accountId:x.stock.id});supply(x,r);
  if(change==='expired')x.advance(300001);if(change==='cancel')x.handoff.cancel(x.u,{id:r.id});
  if(change==='replace'){const next=x.b.inventory(x.admin,{kind:'claude-session',label:'next',email:'next@example.test',sessionKey:key+'next',testOnly:true});x.b.replaceAccount(x.admin,{accountId:x.stock.id,inventoryId:next.id,reason:'fixture'})}
  if(change==='refund'){const q=x.b.requestRefund(x.u,{orderId:x.order.id,reason:'fixture'});x.b.reviewRefund(x.admin,{refundId:q.id,approve:true,reason:'fixture'})}
  if(change==='suspend')x.b.setUser(x.admin,{userId:x.u.id,disabled:true});
  await assert.rejects(()=>x.handoff.open(x.token,{accountId:x.stock.id,id:r.id,target:'email-link',password}),change);
 }
});
test('web/desktop links contain no credentials, require protection and recheck logout races',async t=>{
 const x=setup(t);assert.equal((await x.handoff.open(x.token,{accountId:x.stock.id,target:'desktop',password})).url,'claude://claude.ai/new');assert.equal((await x.handoff.open(x.token,{accountId:x.stock.id,target:'web',password})).url,'https://claude.ai/login');x.pause();await assert.rejects(()=>x.handoff.open(x.token,{accountId:x.stock.id,target:'web',password}),/防护/);
 const y=setup(t);y.secrets.protection=async()=>{y.b.logout(y.token);return status(Date.now())};await assert.rejects(()=>y.handoff.open(y.token,{accountId:y.stock.id,target:'desktop',password}));
});
test('VPS creates independent encrypted credentials and existing exclusive allocation; export authenticates and revocation quarantines',t=>{
 const x=setup(t),r=x.vps.create(x.admin,{name:'my VPS',ip:'8.8.4.4',port:18388,confirmOwned:true,testOnly:true});assert.equal(r.remoteInstalled,false);const files=x.vps.export(x.admin,{id:r.id,password}).files,c=JSON.parse(files['config.json']);assert.equal(Buffer.from(c.password,'base64').length,32);assert.equal(c.method,'2022-blake3-aes-256-gcm');assert.equal(c.server,'0.0.0.0');assert.match(files['chenglu-vps.service'],/RestrictAddressFamilies=AF_INET AF_UNIX/);assert.match(files['install.sh'],/Existing installation/);
 assert(!JSON.stringify([x.vps.list(x.admin),x.b.managedExits.list(x.admin),x.b.adminData(x.admin)]).includes(c.password));assert.throws(()=>x.vps.export(x.u,{id:r.id,password}));assert.throws(()=>x.vps.export(x.admin,{id:r.id,password:'wrong'}));
 const assigned=x.b.managedExits.assign(x.admin,{stockId:r.stockId,generation:1,licenseId:x.license.id});x.b.managedExits.revoke(x.admin,{stockId:r.stockId,assignmentId:assigned.assignmentId,reason:'fixture'});assert.throws(()=>x.vps.export(x.admin,{id:r.id,password}),/撤销/);
});
test('VPS generator rejects private addresses, injection, privileged ports, duplicate exits and unowned servers',t=>{
 const x=setup(t),input={name:'VPS',ip:'8.8.4.4',port:18388,confirmOwned:true,testOnly:true};for(const change of [{ip:'127.0.0.1'},{ip:'8.8.4.4; touch /tmp/x'},{port:22},{port:65536},{confirmOwned:false}])assert.throws(()=>x.vps.create(x.admin,{...input,...change}));x.vps.create(x.admin,input);assert.throws(()=>x.vps.create(x.admin,input),/已有库存/);
});
test('IPQS timezone is optional validated IANA data and does not affect risk verdict',()=>{
 const raw={success:true,fraud_score:10,tor:false,active_tor:false,recent_abuse:false,bot_status:false,proxy:true,vpn:true,country_code:'US',request_id:'fixture'};
 assert.equal(evaluateReputation({...raw,timezone:'America/New_York'},'8.8.4.4').timezone,'America/New_York');assert.equal(evaluateReputation({...raw,timezone:'N/A'},'8.8.4.4').timezone,null);assert.equal(evaluateReputation({...raw,timezone:'shell;rm'},'8.8.4.4').timezone,null);assert.equal(evaluateReputation(raw,'8.8.4.4').verdict,'passed');
});
test('HTTP delivery endpoints enforce owner/admin access, no-store, real route wiring and serve UI asset',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-delivery-http-')),app=createServer({folder,port:0,handoffOptions:{deviceID:()=>x.device.deviceId},protection:async()=>status(Date.now())}),x=seed(app.store,app.business);t.after(async()=>{await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});await new Promise((r,j)=>{app.server.once('error',j);app.server.listen(0,'127.0.0.1',r)});
 const origin='http://127.0.0.1:'+app.server.address().port,post=(path,body,token=x.token)=>fetch(origin+'/api'+path,{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token},body:JSON.stringify(body)});
 const request=await post('/accounts/claude-links',{accountId:x.stock.id}),row=(await request.json()).data;assert.equal(request.headers.get('cache-control'),'no-store');assert.equal((await post('/admin/claude-links',{id:row.id})).status,403);
 assert.equal((await post('/admin/claude-links',{id:row.id,url:'https://claude.ai/magic-link?code=fixture',password,validMinutes:5,fromOfficialEmail:true},x.adminToken)).status,200);
 const opened=await post('/accounts/claude-open',{id:row.id,accountId:x.stock.id,target:'email-link',password});assert.equal(opened.status,200);assert.equal((await opened.json()).data.loginVerified,false);
 const watchResponse=await post('/accounts/claude-watch',{accountId:x.stock.id,password});assert.equal(watchResponse.status,200);assert.equal(watchResponse.headers.get('cache-control'),'no-store');const watch=(await watchResponse.json()).data;
 const waiting=await post('/accounts/claude-poll',{watchToken:watch.watchToken});assert.equal(waiting.status,200);assert.equal((await waiting.json()).data.state,'waiting');
 assert.equal((await post('/admin/claude-links/simulate',{id:watch.id,confirmTest:true})).status,403);assert.equal((await post('/admin/claude-links/simulate',{id:watch.id,confirmTest:true},x.adminToken)).status,200);
 const delivered=await post('/accounts/claude-poll',{watchToken:watch.watchToken});assert.equal(delivered.status,200);assert.equal((await delivered.json()).data.url,'/claude-login-simulation');assert.equal((await post('/accounts/claude-poll',{watchToken:watch.watchToken})).status,403);
 const simulationPage=await fetch(origin+'/claude-login-simulation');assert.equal(simulationPage.status,200);assert.match(await simulationPage.text(),/模拟/);
 assert.equal((await post('/admin/vps',{name:'HTTP VPS',ip:'8.8.4.4',port:18388,confirmOwned:true,testOnly:true},x.adminToken)).status,200);assert.equal((await fetch(origin+'/delivery.js')).status,200);
});
function mail(x,row,patch={}){return {id:randomUUID(),requestId:row.id,recipient:'claude@example.test',receivedAt:x.b.now(),expiresAt:x.b.now()+300000,url:'https://claude.ai/magic-link?token=mail-fixture',...patch}}
test('provider mail validates trust, recipient, current request time, expiry and official URL before encrypted delivery',async t=>{
 const x=setup(t),row=await x.handoff.request(x.u,{accountId:x.stock.id}),message=mail(x,row);
 assert.throws(()=>x.handoff.receive(message),/未经认证/);
 for(const patch of [{recipient:'other@example.test'},{receivedAt:row.createdAt-1},{receivedAt:x.b.now()+6000},{expiresAt:x.b.now()},{expiresAt:x.b.now()+600001},{requestId:'missing'},{url:'https://evil.test/login'},{url:'https://claude.ai/?sessionKey='+key},{url:'https://claude.ai/?bad=%ZZ'}])assert.throws(()=>x.handoff.receive({...message,...patch},{trustedProvider:true}));
 assert.equal(x.handoff.list(x.u)[0].state,'requested');assert.equal(x.s.records('claude-mail-receipt').length,0);
 const accepted=x.handoff.receive(message,{trustedProvider:true});assert.equal(accepted.state,'ready');assert.equal(accepted.simulated,false);assert(!JSON.stringify(x.s.records('claude-mail-receipt')).includes('mail-fixture'));
 assert(!JSON.stringify(x.s.records('claude-handoff')).includes('mail-fixture'));assert.deepEqual(x.handoff.receive(message,{trustedProvider:true}),{duplicate:true});assert.equal(x.s.records('claude-mail-receipt').length,1);
 const opened=await x.handoff.open(x.token,{accountId:x.stock.id,id:row.id,target:'email-link',password});assert.match(opened.url,/mail-fixture/);assert.equal(opened.loginVerified,false);
 assert.deepEqual(x.handoff.receive(message,{trustedProvider:true}),{duplicate:true});await assert.rejects(()=>x.handoff.open(x.token,{accountId:x.stock.id,id:row.id,target:'email-link',password}));
});
test('old provider mail cannot satisfy a later request or persist after device revoke',async t=>{
 const x=setup(t),old=await x.handoff.request(x.u,{accountId:x.stock.id}),message=mail(x,old);x.handoff.cancel(x.u,{id:old.id});x.advance(1);const current=await x.handoff.request(x.u,{accountId:x.stock.id});
 assert.throws(()=>x.handoff.receive(message,{trustedProvider:true}),/结束/);assert.throws(()=>x.handoff.receive({...message,requestId:current.id},{trustedProvider:true}),/当前请求/);
 x.b.unbind(x.u,x.device.deviceId);assert.throws(()=>x.handoff.receive(mail(x,current),{trustedProvider:true}),/结束/);assert.equal(x.s.records('claude-mail-receipt').length,0);
});
test('simulated mail requires admin confirmation and opens only a local labelled result once',async t=>{
 const x=setup(t),row=await x.handoff.request(x.u,{accountId:x.stock.id});assert.throws(()=>x.handoff.simulate(x.u,{id:row.id,confirmTest:true}));assert.throws(()=>x.handoff.simulate(x.admin,{id:row.id,confirmTest:false}));
 const ready=x.handoff.simulate(x.admin,{id:row.id,confirmTest:true});assert.equal(ready.simulated,true);assert.equal(x.s.recordByID('claude-handoff',row.id).data.secret,null);
 const result=await x.handoff.open(x.token,{accountId:x.stock.id,id:row.id,target:'email-link',password});assert.equal(result.url,'/claude-login-simulation');assert.equal(result.simulated,true);assert.equal(result.loginVerified,false);await assert.rejects(()=>x.handoff.open(x.token,{accountId:x.stock.id,id:row.id,target:'email-link',password}));
});
test('watch authenticates once, binds session, waits without link exposure and consumes simulated arrival once',async t=>{
 const x=setup(t);await assert.rejects(()=>x.handoff.watch(x.token,{accountId:x.stock.id,password:'wrong'}));assert.equal(x.handoff.watchers.size,0);
 const watch=await x.handoff.watch(x.token,{accountId:x.stock.id,password}),otherToken=x.b.login({email:x.v.email,password}).token;
 await assert.rejects(()=>x.handoff.poll(otherToken,watch));const waiting=await x.handoff.poll(x.token,watch);assert.equal(waiting.state,'waiting');assert.equal(waiting.url,undefined);
 x.handoff.simulate(x.admin,{id:watch.id,confirmTest:true});const result=await x.handoff.poll(x.token,watch);assert.equal(result.state,'ready');assert.equal(result.url,'/claude-login-simulation');assert.equal(result.loginVerified,false);assert.equal(x.handoff.watchers.size,0);await assert.rejects(()=>x.handoff.poll(x.token,watch));
});
test('watch stops on protection loss, generation change, logout, credentials rotation, revoke or device-token rotation',async t=>{
 for(const change of ['pause','generation','logout','credentials','device','token','expiry','clock']){
  const x=setup(t),watch=await x.handoff.watch(x.token,{accountId:x.stock.id,password});x.handoff.simulate(x.admin,{id:watch.id,confirmTest:true});
  if(change==='pause')x.pause();if(change==='generation')x.secrets.protection=async()=>({...status(x.b.now()),generation:randomUUID()});if(change==='logout')x.b.logout(x.token);
  if(change==='credentials')x.handoff.rotate(x.admin,{accountId:x.stock.id,password,sessionKey:key+'-rotated'});
  if(change==='device')x.b.unbind(x.u,x.device.deviceId);
  if(change==='token')x.b.activate(x.u,{code:x.b.revealCode(x.u,x.license.id).code,installation:'delivery-fixture-machine',name:'Restored',platform:'macos'});
  if(change==='expiry')x.advance(300001);if(change==='clock')x.advance(-1001);
  await assert.rejects(()=>x.handoff.poll(x.token,watch),change);assert.equal(x.handoff.watchers.size,0,change);assert.notEqual(x.s.recordByID('claude-handoff',watch.id).data.state,'opened',change);
 }
});
test('watch revokes older same-session grant and rechecks entitlement after async protection read',async t=>{
 const x=setup(t),first=await x.handoff.watch(x.token,{accountId:x.stock.id,password}),second=await x.handoff.watch(x.token,{accountId:x.stock.id,password});await assert.rejects(()=>x.handoff.poll(x.token,first));assert.equal((await x.handoff.poll(x.token,second)).state,'waiting');
 x.secrets.protection=async()=>{x.b.logout(x.token);return status(x.b.now())};await assert.rejects(()=>x.handoff.poll(x.token,second));assert.equal(x.handoff.watchers.size,0);
});
test('a valid account and protected state cannot open from an unbound or differently bound computer',async t=>{
 const x=setup(t);x.handoff.deviceID=()=>randomUUID();await assert.rejects(()=>x.handoff.request(x.u,{accountId:x.stock.id}),/绑定/);await assert.rejects(()=>x.handoff.open(x.token,{accountId:x.stock.id,target:'web',password}),/绑定/);assert.equal(x.s.records('claude-handoff').length,0);
});

test('VPN conflict blocks Claude web, desktop, mail request and pending automatic delivery',async t=>{
 const x=setup(t),w=await x.handoff.watch(x.token,{accountId:x.stock.id,password});
 x.handoff.simulate(x.admin,{id:w.id,confirmTest:true});
 x.secrets.protection=async()=>({...status(Date.now()),networkConflicts:['Other VPN']});
 for(const target of ['web','desktop','email-link'])await assert.rejects(()=>x.handoff.open(x.token,{accountId:x.stock.id,id:w.id,target,password}));
 await assert.rejects(()=>x.handoff.request(x.u,{accountId:x.stock.id}));await assert.rejects(()=>x.handoff.poll(x.token,{watchToken:w.watchToken}));
 assert.equal(x.s.recordByID('claude-handoff',w.id).data.state,'ready');
});
