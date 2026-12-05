import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,readFileSync,writeFileSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID,verify} from 'node:crypto';
import {Store,hash} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {Reputation,evaluateReputation,publicIPv4} from '../src/reputation.mjs';
import {ClaudeCoverage,coveragePolicy,remainingAtBan} from '../src/claude-coverage.mjs';
import {createServer} from '../src/server.mjs';
const day=86400000,key='fixture-ipqs-private-012345',password='Coverage-test-password-42';
const good=()=>({success:true,fraud_score:12.5,tor:false,active_tor:false,recent_abuse:false,bot_status:false,proxy:true,vpn:true,country_code:'JP',request_id:'fixture-only'});
function setup(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-coverage-')),s=new Store(folder);let now=Date.now();const b=new Business(s,{clock:()=>now});
 t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});
 const u=b.createUser({email:'coverage@example.test',password}),v=b.createUser({email:'other@example.test',password}),admin=s.get("SELECT * FROM users WHERE role='admin'");b.accept(u,{version:b.agreement,accepted:true});b.accept(v,{version:b.agreement,accepted:true});
 const account=b.inventory(admin,{label:'Claude 测试库存',username:'private-username',password:'private-password',testOnly:true}),order=b.createOrder(u,{planId:'bundle',requestKey:'coverage-order'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});
 const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),device=b.activate(u,{code:b.revealCode(u,license.id).code,installation:'coverage-mac',name:'Fixture Mac',platform:'macos'});
 let status={phase:'protected',mode:'protected',owner:process.getuid(),firewallLoaded:true,ipv6Blocked:true,dnsApplied:true,exitIPv4:'8.8.4.4',generation:randomUUID(),mixedPort:18790};
 const protection=async()=>({...status,networkConflicts:[],networkConflictCheckedAt:now/1000-978307200,checkedAt:now/1000-978307200});
 const c=new ClaudeCoverage(b,{protection,probe:async x=>({ip:x.exitIPv4,reachable:true}),fetcher:async()=>Response.json(good()),evidenceMode:'fixture'});c.reputation.configure(admin,{apiKey:key});
 const scan=()=>c.screen(device.deviceToken,{ip:'8.8.4.4',sourceDigest:hash('fixture-provider'),reportId:randomUUID()});
 const decode=e=>JSON.parse(Buffer.from(e.payload,'base64'));
 const enroll=async()=>{const screen=decode(await scan());return c.enroll(u,{screenId:screen.id,accountId:account.id,accepted:true,confirmTest:true,policyVersion:coveragePolicy.version,requestKey:randomUUID()})};
 const claim=(coverage,extra={})=>c.claim(u,{coverageId:coverage.id,occurredAt:now,reason:'测试封号通知和发生时间',requestKey:randomUUID(),confirmTest:true,...extra});
 const review=(id,extra={})=>c.review(admin,{id,decision:'approve',evidenceVerified:true,reason:'已核验模拟证据',confirmTest:true,...extra});
 return {s,b,u,v,admin,folder,account,order,license,device,c,scan,decode,enroll,claim,review,now:()=>now,advance:ms=>now+=ms,status,protection};
}
test('IP reputation validates public IPv4 and treats VPN labels separately from abuse',()=>{
 for(const ip of ['127.0.0.1','10.1.1.1','192.168.1.1','100.64.0.1','198.18.0.1','203.0.113.1','::1','01.2.3.4'])assert.equal(publicIPv4(ip),false,ip);
 assert(publicIPv4('8.8.4.4'));assert.equal(evaluateReputation(good(),'8.8.4.4').verdict,'passed');
 for(const change of [{fraud_score:75},{tor:true},{active_tor:true},{recent_abuse:true},{bot_status:true}])assert.equal(evaluateReputation({...good(),...change},'8.8.4.4').verdict,'excluded');
 for(const change of [{success:false},{fraud_score:'0'},{fraud_score:101},{tor:null},{request_id:''},{country_code:'N/A'},{IP:'1.1.1.1'}])assert.equal(evaluateReputation({...good(),...change},'8.8.4.4').verdict,'unknown');
});
test('Claude claim freezes ban-time amount while waiting for revocation and closes only after settlement',async t=>{
 const x=setup(t),stock=x.b.managedExits.save(x.admin,{testOnly:true,name:'manual coverage fixture',expectedIPv4:'8.8.4.4',provider:{proxies:[{name:'manual fixture',type:'http',server:'127.0.0.1',port:30000,username:'fixture-user',password:'fixture-only-credential'}]}}),assigned=x.b.managedExits.assign(x.admin,{stockId:stock.id,generation:stock.generation,licenseId:x.license.id});
 const coverage=await x.enroll(),claim=x.claim(coverage),waiting=x.review(claim.id);assert.equal(waiting.state,'revoking');assert.equal(waiting.amount,claim.amount);assert.notEqual(x.b.ticket(x.u,claim.ticketId).state,'closed');assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',x.order.id).state,'paid');assert.equal(x.review(claim.id).refundId,waiting.refundId);assert.throws(()=>x.review(claim.id,{decision:'reject'}),/其他结论/);
 x.advance(25*day);x.b.commerce.confirmRefundRevocation(x.admin,{refundId:waiting.refundId,resourceId:assigned.assignmentId,confirmTest:true,evidence:'TEST supplier confirms old credentials and existing connections have been revoked'});
 const done=x.review(claim.id);assert.equal(done.state,'refunded');assert.equal(done.amount,claim.amount);assert.equal(x.b.ticket(x.u,claim.ticketId).state,'closed');assert.equal(x.s.records('refund').length,1);assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',x.order.id).state,'refunded');
});
test('IPQS key is encrypted, never returned, and requests use fixed HTTPS host and bounded options',async t=>{
 const x=setup(t);let calls=0;
 x.c.reputation.fetcher=async(url,options)=>{calls++;assert.equal(url.origin,'https://ipqualityscore.com');assert(url.pathname.endsWith('/'+key+'/8.8.4.4'));assert.equal(url.searchParams.get('strictness'),'1');assert.equal(options.redirect,'error');assert(options.signal);return Response.json(good())};
 const a=await x.c.reputation.lookup('8.8.4.4'),b=await x.c.reputation.lookup('8.8.4.4');assert.equal(a.id,b.id);assert.equal(calls,1);
 assert(!JSON.stringify(x.c.reputation.status(x.admin)).includes(key));assert(!JSON.stringify(x.s.records('reputation-settings')).includes(key));assert(!JSON.stringify(x.s.all('SELECT * FROM audit')).includes(key));
 x.advance(86400001);await x.c.reputation.lookup('8.8.4.4');assert.equal(calls,2);assert.throws(()=>x.c.reputation.configure(x.u,{apiKey:key}),/管理员/);
});
test('missing key, quota error, malformed response, oversized body and transport error never pass',async t=>{
 const x=setup(t);x.c.reputation.configure(x.admin,{remove:true});assert.equal((await x.c.reputation.lookup('8.8.4.4')).verdict,'unknown');
 for(const f of [async()=>new Response('quota',{status:429}),async()=>new Response('{'),async()=>new Response('x'.repeat(33000)),async()=>{throw new Error(key)}]){
  x.c.reputation.configure(x.admin,{apiKey:key});x.c.reputation.fetcher=f;const r=await x.c.reputation.lookup('8.8.4.4');assert.equal(r.verdict,'unknown');assert(!JSON.stringify(r).includes(key));
 }
});
test('credential rotation and revoked device during a query cannot publish a passing screen',async t=>{
 const x=setup(t);x.c.reputation.fetcher=async()=>{x.c.reputation.configure(x.admin,{apiKey:key+'rotated'});return Response.json(good())};await assert.rejects(x.scan(),/配置已改变/);assert.equal(x.s.records('claude-screen').length,0);
 x.c.reputation.fetcher=async()=>{x.b.unbind(x.u,x.device.deviceId);return Response.json(good())};await assert.rejects(x.scan(),/凭据无效/);assert.equal(x.s.records('claude-screen').length,0);
});
test('device screening response is signed, bound to source/device, and simulation is explicit',async t=>{
 const x=setup(t),e=await x.scan(),r=x.decode(e);assert(verify(null,Buffer.from(e.payload,'base64'),x.s.keys.publicKey,Buffer.from(e.signature,'base64')));assert.equal(r.deviceId,x.device.deviceId);assert.equal(r.sourceDigest,hash('fixture-provider'));assert.equal(r.evidenceMode,'fixture');assert.equal(r.topic,'claude-screening');assert(!JSON.stringify(r).includes(key));
});
test('Swift consumes server signatures and rejects forged, stale, mismatched and fixture connection receipts',async t=>{
 const x=setup(t),e=await x.scan(),r=x.decode(e);writeFileSync(join(x.folder,'receipt.json'),JSON.stringify(e));writeFileSync(join(x.folder,'key.pem'),x.s.keys.publicKey);writeFileSync(join(x.folder,'context.json'),JSON.stringify({...r,now:x.now()}));
 const output=execFileSync('.build/node-reputation-probe',[x.folder],{encoding:'utf8',timeout:10000});assert(output.includes('12 reputation receipt checks passed'));writeFileSync('test-output/node-reputation-core.txt',output);
});
test('coverage requires agreement, current owned account, passing reputation and independent guard/Claude probes',async t=>{
 const x=setup(t),r=x.decode(await x.scan()),input={screenId:r.id,accountId:x.account.id,accepted:true,confirmTest:true,policyVersion:coveragePolicy.version,requestKey:randomUUID()};
 await assert.rejects(x.c.enroll(x.v,input),/无权/);await assert.rejects(x.c.enroll(x.u,{...input,accepted:false}),/条款/);
 x.status.ipv6Blocked=false;await assert.rejects(x.c.enroll(x.u,input));x.status.ipv6Blocked=true;
 x.c.probe=async()=>({ip:'1.1.1.1',reachable:true});await assert.rejects(x.c.enroll(x.u,input),/独立验证/);
 x.c.probe=async()=>({ip:'8.8.4.4',reachable:false});await assert.rejects(x.c.enroll(x.u,input),/独立验证/);
 x.c.probe=async()=>{x.status.generation=randomUUID();return {ip:'8.8.4.4',reachable:true}};await assert.rejects(x.c.enroll(x.u,input),/会话发生变化/);assert.equal(x.s.records('claude-coverage').length,0);
});
test('enrollment is idempotent and preserves immutable financial and evidence context',async t=>{
 const x=setup(t),r=x.decode(await x.scan()),input={screenId:r.id,accountId:x.account.id,accepted:true,confirmTest:true,policyVersion:coveragePolicy.version,requestKey:randomUUID()};const c=await x.c.enroll(x.u,input);assert.equal((await x.c.enroll(x.u,input)).id,c.id);assert.equal(c.paidAmount,x.order.amount);assert.equal(c.reputationId,r.reputationId);assert.equal(c.policy.selfSuppliedAirports,true);assert.equal(c.coveredUntil-x.now(),60000);assert.equal(x.s.records('claude-coverage').length,1);
 await assert.rejects(x.c.enroll(x.u,{...input,accountId:'other'}),/请求编号/);
});
test('monitor extends only continuous verified leases and keeps historical coverage on exit change',async t=>{
 const x=setup(t),c=await x.enroll();x.advance(20000);await x.c.monitor();const until=x.s.recordByID('claude-coverage',c.id).data.coveredUntil;assert(until>c.coveredUntil);
 x.status.exitIPv4='1.1.1.1';x.advance(10000);await x.c.monitor();const stopped=x.s.recordByID('claude-coverage',c.id).data;assert.equal(stopped.state,'needs-recheck');assert.equal(stopped.coveredUntil,until);
 x.advance(day);assert.equal(x.claim(c,{occurredAt:c.startsAt+1000}).state,'pending');
});
test('backend downtime and stale reputation stop renewal without backfilling gaps',async t=>{
 const x=setup(t),c=await x.enroll();x.advance(61000);await x.c.monitor();const stopped=x.s.recordByID('claude-coverage',c.id).data;assert.equal(stopped.state,'needs-recheck');assert.equal(stopped.coveredUntil,c.coveredUntil);assert.throws(()=>x.claim(c),/时段/);
});
test('remaining-time refund uses exact occurrence time and floors cents',()=>{
 assert.equal(remainingAtBan(10001,0,10000,5001),4999);assert.throws(()=>remainingAtBan(100,0,null,1));assert.throws(()=>remainingAtBan(100,0,100,100));
});
test('historical claim survives later provider failure and freezes amount despite delayed review',async t=>{
 const x=setup(t);x.advance(10*day);const c=await x.enroll();x.advance(1000);const r=x.claim(c),expected=remainingAtBan(x.order.amount,x.license.starts,x.license.expires,x.now());assert.equal(r.amount,expected);
 x.c.reputation.configure(x.admin,{remove:true});x.advance(25*day);const done=x.review(r.id);assert.equal(done.state,'refunded');assert.equal(done.amount,expected);assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',x.order.id).state,'refunded');assert.equal(x.s.get('SELECT revoked FROM devices WHERE id=?',x.device.deviceId).revoked,1);assert.equal(x.b.ticket(x.u,r.ticketId).state,'closed');assert.equal(x.review(r.id).refundId,done.refundId);assert.equal(x.s.records('refund').length,1);assert.equal(x.s.recordByID('claude-coverage',c.id).data.state,'closed');
});
test('invalid ownership, future/uncovered occurrence, late claims and duplicate intent are rejected',async t=>{
 const x=setup(t),c=await x.enroll();assert.throws(()=>x.claim(c,{occurredAt:x.now()+1}),/时段/);assert.throws(()=>x.claim(c,{occurredAt:c.startsAt-1}),/时段/);
 const key=randomUUID(),r=x.claim(c,{requestKey:key});assert.equal(x.claim(c,{requestKey:key}).id,r.id);assert.throws(()=>x.claim(c,{requestKey:key,reason:'changed'}),/请求编号/);assert.throws(()=>x.c.claim(x.v,{coverageId:c.id,occurredAt:x.now(),requestKey:randomUUID(),reason:'claim',confirmTest:true}),/无权/);
 const y=setup(t),d=await y.enroll();y.advance(31*day);assert.throws(()=>y.claim(d,{occurredAt:d.startsAt}),/30天/);
});
test('claim excludes duplicate refunds and upgrades while pending',async t=>{
 const x=setup(t),c=await x.enroll();x.claim(c);assert.throws(()=>x.b.requestRefund(x.u,{orderId:x.order.id,reason:'double refund'}),/保障申请/);assert.throws(()=>x.claim(c),/已有保障申请/);assert.throws(()=>x.b.commerce.upgradeQuote(x.u,{sourceLicenseId:x.license.id,planId:'annual'}),/保障正在审核/);
});
test('rejection, bounded appeal, evidence confirmation and approval are linked to same frozen quote',async t=>{
 const x=setup(t),c=await x.enroll(),r=x.claim(c);assert.throws(()=>x.review(r.id,{evidenceVerified:false}),/核验/);x.review(r.id,{decision:'reject'});x.advance(day);const appealed=x.c.appeal(x.u,{id:r.id,reason:'补充封号邮件证据'});assert.equal(appealed.amount,r.amount);assert.equal(appealed.state,'pending');assert.equal(x.review(r.id).state,'refunded');assert.throws(()=>x.c.appeal(x.u,{id:r.id,reason:'again'}),/仅未通过/);
});
test('late ticket failure rolls back wallet payment, entitlement, refund and claim; retry pays once',async t=>{
 const x=setup(t),c=await x.enroll(),r=x.claim(c);x.s.run('INSERT INTO ledger VALUES(?,?,?,?,?,?)',randomUUID(),x.u.id,x.order.id,-x.order.amount,'purchase',x.now());const balance=x.b.balance(x.u.id),reply=x.b.replyTicket.bind(x.b);x.b.replyTicket=()=>{throw new Error('ticket failure')};assert.throws(()=>x.review(r.id),/ticket failure/);assert.equal(x.b.balance(x.u.id),balance);assert.equal(x.s.records('refund').length,0);assert.equal(x.s.get('SELECT state FROM licenses WHERE id=?',x.license.id).state,'active');assert.equal(x.s.recordByID('claude-claim',r.id).data.state,'pending');x.b.replyTicket=reply;assert.equal(x.review(r.id).amount,r.amount);x.review(r.id);assert.equal(x.b.balance(x.u.id),balance+r.amount);
});
test('HTTP user/admin flow keeps key private, distinguishes fixture and serves UI',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-coverage-http-'));let guard={phase:'protected',mode:'protected',owner:process.getuid(),firewallLoaded:true,ipv6Blocked:true,dnsApplied:true,exitIPv4:'8.8.4.4',generation:randomUUID(),mixedPort:18790};
 const app=createServer({folder,port:0,protection:async()=>({...guard,networkConflicts:[],networkConflictCheckedAt:Date.now()/1000-978307200,checkedAt:Date.now()/1000-978307200}),coverageOptions:{fetcher:async()=>Response.json(good()),probe:async()=>({ip:'8.8.4.4',reachable:true}),evidenceMode:'fixture'}});await new Promise(r=>app.server.listen(0,'127.0.0.1',r));t.after(async()=>{await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const origin='http://127.0.0.1:'+app.server.address().port,b=app.business,s=app.store,admin=s.get("SELECT * FROM users WHERE role='admin'");
 // Authenticated sessions seeded via normal login; no API bypass switches exist.
 b.changePassword(admin,{current:readFileSync(join(folder,'首次管理员登录.txt'),'utf8').match(/密码[：:]\s*(\S+)/)?.[1],password:password});
 const at=b.login({email:admin.email,password}).token,u=b.createUser({email:'http@example.test',password});b.accept(u,{accepted:true,version:b.agreement});const ut=b.login({email:u.email,password}).token;
 const req=async(path,body,token=ut)=>{const r=await fetch(origin+'/api'+path,{method:body===undefined?'GET':'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token},body:body===undefined?undefined:JSON.stringify(body)});const data=await r.json();return {status:r.status,...data}};
 assert.equal((await req('/admin/reputation',{apiKey:key})).status,403);assert.equal((await req('/admin/reputation',{apiKey:key},at)).data.configured,true);
 const stock=b.inventory(admin,{label:'HTTP fixture',username:'test',password:'test',testOnly:true}),order=b.createOrder(u,{planId:'bundle',requestKey:'http-order'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),d=b.activate(u,{code:b.revealCode(u,license.id).code,installation:'http-mac',name:'HTTP Mac',platform:'macos'});
 const e=await req('/device/reputation',{ip:'8.8.4.4',sourceDigest:hash('http'),reportId:randomUUID()},d.deviceToken);assert.equal(e.status,200);const screen=JSON.parse(Buffer.from(e.data.payload,'base64'));
 const c=await req('/claude/coverage',{accountId:stock.id,screenId:screen.id,requestKey:'http-enroll',policyVersion:coveragePolicy.version,accepted:true,confirmTest:true});assert.equal(c.status,200,JSON.stringify(c));
 const r=await req('/claude/claims',{coverageId:c.data.id,occurredAt:c.data.startsAt,reason:'模拟封号证据',requestKey:'http-claim',confirmTest:true});assert.equal(r.status,200);
 const done=await req('/admin/claude/review',{id:r.data.id,decision:'approve',evidenceVerified:true,confirmTest:true,reason:'模拟证据核验完成'},at);assert.equal(done.data.state,'refunded');assert.equal((await req('/claude/coverage')).data.claims[0].state,'refunded');
 const js=await fetch(origin+'/claude-coverage.js');assert.equal(js.status,200);assert((await js.text()).includes('Claude'));assert(!JSON.stringify((await req('/admin/reputation',undefined,at))).includes(key));
});

test('24h signed reputation renews near expiry, does not re-query after one hour, and preserves explicit risk verdict',async t=>{
 const x=setup(t);let calls=0;let response=good();x.c.reputation.fetcher=async()=>{calls++;return Response.json(response)};
 const input={ip:'8.8.4.4',sourceDigest:hash('renewal-fixture'),reportId:randomUUID()};
 const first=x.decode(await x.c.screen(x.device.deviceToken,input));assert.equal(first.expiresAt-first.issuedAt,86400000);
 x.advance(3600001);const hour=x.decode(await x.c.screen(x.device.deviceToken,{...input,renew:true}));assert.equal(calls,1);assert.equal(hour.expiresAt,first.expiresAt);
 x.advance(81000000);const renewed=x.decode(await x.c.screen(x.device.deviceToken,{...input,renew:true}));assert.equal(calls,2);assert(renewed.expiresAt>first.expiresAt);assert.equal(renewed.expiresAt-renewed.issuedAt,86400000);
 x.advance(84600001);response={...good(),recent_abuse:true};const excluded=x.decode(await x.c.screen(x.device.deviceToken,{...input,renew:true}));assert.equal(calls,3);assert.equal(excluded.verdict,'excluded');assert.equal(excluded.ip,input.ip);
});
