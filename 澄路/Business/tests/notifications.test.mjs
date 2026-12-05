import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {randomUUID,verify} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {deviceNotifications} from '../src/notifications.mjs';
import {createServer} from '../src/server.mjs';
const password='Notification-Fixture-Only-2026',day=86400000;
function setup(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-notify-')),s=new Store(folder);let now=Date.now();const b=new Business(s,{clock:()=>now});t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});
 const admin=s.get("SELECT * FROM users WHERE role='admin'"),u=b.createUser({email:'notify@example.test',password}),v=b.createUser({email:'other@example.test',password});b.accept(u,{version:b.agreement,accepted:true});
 const l=b.trial(u),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'notify-fixture',name:'Fixture',platform:'macos'});
 const read=(after=null)=>{const nonce=randomUUID(),envelope=deviceNotifications(b,d.deviceToken,{nonce,after});assert(verify(null,Buffer.from(envelope.payload,'base64'),s.keys.publicKey,Buffer.from(envelope.signature,'base64')));return JSON.parse(Buffer.from(envelope.payload,'base64'))};
 return {folder,s,b,u,v,admin,l,d,read,now:()=>now,advance:ms=>now+=ms};
}
test('signed unread count matches inbox, respects ownership/read marks and published announcements',t=>{
 const x=setup(t),own=randomUUID(),other=randomUUID(),announcement=randomUUID(),draft=randomUUID();
 x.s.record('notice',own,x.u.id,{title:'private-inbox-title',body:'private-inbox-body',kind:'ticket_reply'});
 x.s.record('notice',other,x.v.id,{title:'other-private',body:'other-private',kind:'ticket_reply'});
 x.s.record('announcement',announcement,null,{title:'public',body:'published',published:true});
 x.s.record('announcement',draft,null,{title:'draft-private',body:'draft',published:false});
 const before=x.read();assert.equal(before.unreadCount,x.b.messages(x.u).filter(m=>!m.read).length);assert(!JSON.stringify(before).includes('private'));
 x.b.readMessage(x.v,announcement);assert.equal(x.read().unreadCount,before.unreadCount);
 x.b.readMessage(x.u,own);x.b.readMessage(x.u,announcement);assert.equal(x.read().unreadCount,before.unreadCount-2);
 x.s.record('announcement',announcement,null,{title:'public',body:'withdrawn',published:false});assert.equal(x.read().unreadCount,x.b.messages(x.u).filter(m=>!m.read).length);
});
test('first notification request establishes baseline and replies expose no ticket or account text',t=>{
 const x=setup(t);x.b.notice(x.u.id,'旧回复','不可发送的工单正文','ticket_reply');const first=x.read();assert.equal(first.items.length,0);
 const ticket=x.b.createTicket(x.u,{category:'建议或其他',title:'private-title',body:'private-body'});x.b.replyTicket(x.admin,ticket.id,{body:'private-reply'});x.b.notice(x.v.id,'other','other-private','ticket_reply');
 const f=x.read(first.nextSequence);assert.equal(f.items.length,1);assert.equal(f.items[0].kind,'ticket_reply');assert(!JSON.stringify(f).includes('private'));assert.equal(x.read(f.nextSequence).items.length,0);
});
test('notice cursor pages in stable order and catches up more than 100 replies without loss',t=>{
 const x=setup(t),first=x.read();for(let i=0;i<120;i++)x.b.notice(x.u.id,'reply','private','ticket_reply');
 const a=x.read(first.nextSequence),b=x.read(a.nextSequence);assert.equal(a.items.length,100);assert.equal(b.items.length,20);assert.equal(new Set([...a.items,...b.items].map(i=>i.id)).size,120);assert.equal(b.nextSequence,b.latestSequence);assert.equal(x.read(b.nextSequence).items.length,0);
});
test('natural expiry retains read-only reminders while configuration access remains denied',t=>{
 const x=setup(t);x.advance(8*day);const f=x.read();assert(f.license.active);assert(f.license.expiresAt<x.now());assert.throws(()=>x.b.config(x.d.deviceToken),/到期/);assert(!('exits' in f));assert(!('deviceToken' in f));
});
test('revocation, user suspension and credential rotation stop the notification reader',t=>{
 for(const mode of ['revoke','suspend','rotate']){const x=setup(t);if(mode==='revoke')x.b.unbind(x.u,x.d.deviceId);if(mode==='suspend')x.b.setUser(x.admin,{userId:x.u.id,disabled:true});if(mode==='rotate')x.b.activate(x.u,{code:x.b.revealCode(x.u,x.l.id).code,installation:'notify-fixture',name:'Fixture',platform:'macos'});assert.throws(()=>x.read(),/无效/)}
});
test('future cursor resets without replay and malformed request inputs are rejected',t=>{
 const x=setup(t);const f=x.read(999999);assert.equal(f.reset,true);assert.equal(f.items.length,0);assert.equal(f.nextSequence,f.latestSequence);
 for(const after of [-1,1.5,'1',Number.MAX_SAFE_INTEGER+1])assert.throws(()=>deviceNotifications(x.b,x.d.deviceToken,{nonce:randomUUID(),after}),/游标/);
 assert.throws(()=>deviceNotifications(x.b,x.d.deviceToken,{nonce:'-'.repeat(36)}),/标识/);
 assert.throws(()=>deviceNotifications(x.b,'wrong',{nonce:randomUUID()}),/凭据/);
});
test('same-plan renewal moves notification expiry to the new entitlement',t=>{
 const x=setup(t);function buy(key){const o=x.b.createOrder(x.u,{planId:'bundle',requestKey:key});x.b.sandboxPay(x.u,{orderId:o.id,confirmTest:true});return x.s.get('SELECT * FROM licenses WHERE order_id=?',o.id)}
 const first=buy('one'),bound=x.b.activate(x.u,{code:x.b.revealCode(x.u,first.id).code,installation:'paid-notify',name:'Paid',platform:'macos'}),next=buy('two');x.advance(31*day);
 const f=JSON.parse(Buffer.from(deviceNotifications(x.b,bound.deviceToken,{nonce:randomUUID()}).payload,'base64'));assert.equal(f.license.id,next.id);assert.equal(f.license.expiresAt,next.expires);
});
test('HTTP notification route requires device credential and same-origin, not account session',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-notify-http-')),app=createServer({folder,port:0}),b=app.business,u=b.createUser({email:'http@example.test',password});b.accept(u,{version:b.agreement,accepted:true});const l=b.trial(u),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'http-notify',name:'Fixture',platform:'macos'});
 await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve)});t.after(async()=>{await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});const base='http://127.0.0.1:'+app.server.address().port;
 async function call(token,origin){return fetch(base+'/api/device/notifications',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token,...(origin?{Origin:origin}:{})},body:JSON.stringify({nonce:randomUUID()})})}
 assert.equal((await call(d.deviceToken)).status,200);assert.equal((await call(d.deviceToken,'https://other.example')).status,403);assert.equal((await call(b.login({email:u.email,password}).token)).status,401);
});
test('real backend signed notification envelope is accepted by the Swift verifier',t=>{
 const x=setup(t),nonce=randomUUID(),envelope=deviceNotifications(x.b,x.d.deviceToken,{nonce});writeFileSync(join(x.folder,'feed.json'),JSON.stringify(envelope));writeFileSync(join(x.folder,'key.pem'),x.s.keys.publicKey);
 const output=execFileSync(resolve('.build/notification-probe'),['--verify',join(x.folder,'feed.json'),join(x.folder,'key.pem'),x.d.deviceId,nonce,String(x.now())],{encoding:'utf8'});assert.match(output,/verified/);
});
test('network notifications have an independent private cursor, ownership and baseline',t=>{
 const x=setup(t),nonce=randomUUID(),read=(afterNetwork=null)=>JSON.parse(Buffer.from(deviceNotifications(x.b,x.d.deviceToken,{nonce,after:0,afterNetwork}).payload,'base64'));
 const initial=read();assert.equal(initial.network.items.length,0);
 x.b.notice(x.v.id,'other','PRIVATE_OTHER','network_quota');
 for(let i=0;i<102;i++)x.b.notice(x.u.id,'PRIVATE_TITLE','PRIVATE_CONTENT','network_quota');
 const a=read(initial.network.nextSequence),b=read(a.network.nextSequence);assert.equal(a.network.items.length,100);assert.equal(b.network.items.length,2);assert.equal(a.items.length,0);assert.equal(a.latestSequence,0);assert.ok(!JSON.stringify(a).includes('PRIVATE'));
 assert.equal(read(b.network.nextSequence).network.items.length,0);assert.equal(new Set([...a.network.items,...b.network.items].map(i=>i.id)).size,102);
 const reset=read(999999);assert.equal(reset.network.reset,true);assert.equal(reset.network.items.length,0);
 for(const bad of [-1,1.5,'1',Number.MAX_SAFE_INTEGER+1])assert.throws(()=>read(bad),/游标/);
 const envelope=deviceNotifications(x.b,x.d.deviceToken,{nonce,afterNetwork:0});writeFileSync(join(x.folder,'quota.json'),JSON.stringify(envelope));writeFileSync(join(x.folder,'quota.pem'),x.s.keys.publicKey);
 const output=execFileSync(resolve('.build/notification-probe'),['--verify-network',join(x.folder,'quota.json'),join(x.folder,'quota.pem'),x.d.deviceId,nonce,String(x.now()),'0'],{encoding:'utf8'});assert.match(output,/verified/);
});
