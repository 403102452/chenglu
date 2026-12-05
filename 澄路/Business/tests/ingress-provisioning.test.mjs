import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import http from 'node:http';
import {once} from 'node:events';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {Store} from '../src/store.mjs';
import {createServer} from '../src/server.mjs';
import {Business} from '../src/service.mjs';
import {IngressProvisioning} from '../src/ingress-provisioning.mjs';
import {ingressControl} from '../src/ingress-client.mjs';
import {IngressStore} from '../../Ingress/src/store.mjs';
import {createIngress} from '../../Ingress/src/server.mjs';
import {listenControl} from '../../Ingress/src/control.mjs';
const password='Business-ingress-fixture-54321';
async function fixture(t,{policy={monthlyBytes:1000000,rateMbps:10,connections:4,overage:'suspend',existingConnections:'disconnect'}}={}){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-bridge-'));let now=Date.now();
 const s=new Store(join(folder,'business')),b=new Business(s,{clock:()=>now}),is=new IngressStore(join(folder,'ingress'),{clock:()=>now});
 const target=net.createServer(socket=>{socket.on('error',()=>{});socket.pipe(socket)});await new Promise(r=>target.listen(0,'127.0.0.1',r));
 const ingress=createIngress({store:is,egressIPv4:'127.0.0.1',allowLoopbackTargets:true,maintenanceMs:20});await ingress.listen();const local=await listenControl(ingress);
 const options={directory:is.folder,server:'127.0.0.1',port:ingress.server.address().port,expectedIPv4:'203.0.113.7'},bridge=new IngressProvisioning(b,options),admin=s.get("SELECT * FROM users WHERE role='admin'");
 b.plan(admin,{...b.plans().find(p=>p.id==='bundle'),managedNetworkPolicy:policy});
 const sockets=new Set();t.after(async()=>{await bridge.stop();for(const socket of sockets)socket.destroy();await local.close();await ingress.close();await new Promise(r=>target.close(r));is.close();s.close();rmSync(folder,{recursive:true,force:true})});
 function customer(email,{wallet=false}={}){const u=b.createUser({email,password});b.accept(u,{version:b.agreement,accepted:true});if(wallet){const fund=b.createOrder(u,{kind:'recharge',amount:100000,requestKey:'refund-wallet-fund'});b.sandboxPay(u,{orderId:fund.id,confirmTest:true})}const order=b.createOrder(u,{planId:'bundle',requestKey:'purchase-fixture'});if(wallet)b.walletPay(u,{orderId:order.id});else b.sandboxPay(u,{orderId:order.id,confirmTest:true});const l=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),device=b.activate(u,{code:b.revealCode(u,l.id).code,installation:email,name:'Fixture Mac',platform:'macos'});return {u,l,device,order}}
 const config=who=>JSON.parse(Buffer.from(b.config(who.device.deviceToken).payload,'base64'));
 const provision=(who,key='open-'+who.u.id)=>bridge.provision(admin,{licenseId:who.l.id,name:'固定出口',requestKey:key});
 const proxy=who=>config(who).exits.find(e=>e.source==='managed').provider.proxies[0];
 const tunnel=p=>new Promise((resolve,reject)=>{const req=http.request({host:p.server,port:p.port,method:'CONNECT',path:'127.0.0.1:'+target.address().port,agent:false,headers:{'Proxy-Authorization':'Basic '+Buffer.from(p.username+':'+p.password).toString('base64')}});req.on('error',reject);req.setTimeout(2500,()=>req.destroy(Error('Tunnel timeout')));req.on('connect',(res,socket)=>{sockets.add(socket);socket.on('error',()=>{});resolve({code:res.statusCode,socket})});req.end()});
 return {folder,s,b,is,ingress,bridge,admin,options,customer,config,provision,proxy,tunnel,advance:ms=>now+=ms,clock:()=>now};
}
async function echo(socket,text){const response=once(socket,'data');socket.write(text);return (await response)[0].toString()}
async function closed(socket){if(socket.destroyed)return;await Promise.race([once(socket,'close'),new Promise((_,reject)=>{const t=setTimeout(()=>reject(Error('Still connected')),2000);t.unref()})])}

test('authoritative soft quota creates one durable owner notice while traffic and other users continue',async t=>{
 const x=await fixture(t,{policy:{monthlyBytes:8,rateMbps:10,connections:4,overage:'notify',existingConnections:'disconnect'}}),a=x.customer('quota@example.test'),b=x.customer('quota-other@example.test');
 const j=await x.provision(a);await x.provision(b);const p=x.proxy(a),connection=await x.tunnel(p);
 assert.equal(await echo(connection.socket,'abcd'),'abcd');await x.bridge.reconcile();
 const notices=who=>x.b.messages(who.u).filter(n=>n.kind==='network_quota');assert.equal(notices(a).length,1);assert.equal(notices(b).length,0);assert.equal(x.bridge.get(j.id).data.state,'active');assert.equal(await echo(connection.socket,'more'),'more');
 await x.bridge.reconcile();const reopened=new Store(join(x.folder,'business'));const clone=new IngressProvisioning(new Business(reopened,{clock:x.clock}),x.options);try{await clone.reconcile()}finally{await clone.stop();reopened.close()}
 assert.equal(notices(a).length,1);assert.ok(!JSON.stringify(notices(a)).includes(p.password));
 // Next UTC calendar month has its own budget and alert, with the same credential.
 const next=Date.UTC(new Date(x.clock()).getUTCFullYear(),new Date(x.clock()).getUTCMonth()+1,1)+1000;
 x.s.run('UPDATE licenses SET expires=? WHERE id=?',next+86400000,a.l.id);x.advance(next-x.clock());await x.bridge.reconcile();assert.equal(notices(a).length,1);
 const fresh=await x.tunnel(x.proxy(a));assert.equal(await echo(fresh.socket,'abcd'),'abcd');await x.bridge.reconcile();assert.equal(notices(a).length,2);
});
test('hard quota reminder follows actual server rejection and never notifies another user',async t=>{
 const x=await fixture(t,{policy:{monthlyBytes:8,rateMbps:10,connections:4,overage:'suspend',existingConnections:'disconnect'}}),a=x.customer('hard-quota@example.test'),b=x.customer('hard-other@example.test'),j=await x.provision(a);await x.provision(b);
 const p=x.proxy(a),connection=await x.tunnel(p);assert.equal(await echo(connection.socket,'abcd'),'abcd');await closed(connection.socket);await x.bridge.reconcile();
 assert.equal(x.bridge.get(j.id).data.state,'quota-exhausted');assert.equal((await x.tunnel(p)).code,403);assert.equal((await x.tunnel(x.proxy(b))).code,200);
 const notices=x.b.messages(a.u).filter(n=>n.kind==='network_quota');assert.equal(notices.length,1);assert.match(JSON.stringify(notices),/暂停该自营线路/);assert.equal(x.b.messages(b.u).filter(n=>n.kind==='network_quota').length,0);
 await x.bridge.reconcile();assert.equal(x.b.messages(a.u).filter(n=>n.kind==='network_quota').length,1);
});
test('inbox write rollback retries later without clearing a healthy lease or duplicating the notice',async t=>{
 const x=await fixture(t,{policy:{monthlyBytes:8,rateMbps:10,connections:4,overage:'notify',existingConnections:'disconnect'}}),a=x.customer('quota-retry@example.test'),j=await x.provision(a),connection=await x.tunnel(x.proxy(a));
 await echo(connection.socket,'abcd');const original=x.b.notice.bind(x.b);
 x.b.notice=(...args)=>{const result=original(...args);if(args[3]==='network_quota')throw Error('PRIVATE_DATABASE_DETAIL');return result};
 await x.bridge.reconcile();assert.equal(x.bridge.get(j.id).data.state,'active');assert.equal(x.b.messages(a.u).filter(n=>n.kind==='network_quota').length,0);assert.equal(x.s.records('network-quota-marker').length,0);assert.equal(await echo(connection.socket,'more'),'more');
 x.b.notice=original;await x.bridge.reconcile();await x.bridge.reconcile();assert.equal(x.b.messages(a.u).filter(n=>n.kind==='network_quota').length,1);assert.equal(x.s.records('network-quota-marker').length,1);
});

test('paid allocation creates separate live credentials sharing fixed IP; real usage and revoke preserve other user and BYO',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test'),b=x.customer('bob@example.test');
 const aj=await x.provision(a),bj=await x.provision(b);assert.equal(aj.state,'active');assert.equal(bj.state,'active');
 const ap=x.proxy(a),bp=x.proxy(b);assert.notEqual(ap.username,bp.username);assert.notEqual(ap.password,bp.password);
 const aa=await x.tunnel(ap),bb=await x.tunnel(bp);assert.equal(aa.code,200);assert.equal(bb.code,200);assert.equal(await echo(aa.socket,'hello'),'hello');
 await x.bridge.reconcile();const measured=x.b.listExits(a.u)[0].network;assert.equal(measured.usage.source,'ingress-authoritative');assert.equal(measured.usage.uploadBytes,5);assert.equal(measured.usage.downloadBytes,5);assert.equal(measured.usage.connections,1);assert.equal(measured.authority.publicExitVerified,false);
 const self=x.b.saveExit(a.u,{name:'BYO',provider:{proxies:[{name:'BYO',type:'socks5',server:'127.0.0.1',port:30000}]}});
 x.b.managedExits.revoke(x.admin,{stockId:aj.stockId,assignmentId:aj.assignmentId,reason:'fixture revoke'});await x.bridge.reconcile();await closed(aa.socket);
 assert.equal((await x.tunnel(ap)).code,407);assert.equal(await echo(bb.socket,'other user'),'other user');assert.deepEqual(x.config(a).exits.map(e=>e.id),[self.id]);
 assert.equal(x.b.listExits(a.u).find(e=>e.source==='managed').network.authority.credentialRevocation,'confirmed');
 const listed=JSON.stringify(x.bridge.list(x.admin));assert(!listed.includes(ap.password));assert(!listed.includes(ap.username));assert(!JSON.stringify(x.s.all('SELECT * FROM audit')).includes(ap.password));
});
test('multiple entries project one assignment and user credential with mandatory common TLS identity',async t=>{
 const x=await fixture(t),a=x.customer('multi-entry@example.test'),b=x.customer('multi-entry-other@example.test');
 const options={...x.options,tls:true,sni:'ingress.example.test',entries:[{server:'entry2.example.test',port:443},{server:'entry3.example.test',port:8443}]};
 const bridge=new IngressProvisioning(x.b,options);t.after(()=>bridge.stop());
 for(const who of [a,b])await bridge.provision(x.admin,{licenseId:who.l.id,name:'多入口固定出口',requestKey:'multi-'+who.u.id});
 const exits=x.config(a).exits;assert.equal(exits.length,1);const nodes=exits[0].provider.proxies;
 assert.equal(nodes.length,3);assert.equal(new Set(nodes.map(n=>n.username)).size,1);assert.equal(new Set(nodes.map(n=>n.password)).size,1);
 assert(nodes.every(n=>n.tls===true&&n.sni===options.sni&&n['skip-cert-verify']===false));
 assert.notEqual(nodes[0].username,x.proxy(b).username);assert.notEqual(nodes[0].password,x.proxy(b).password);
 assert.equal(x.s.records('ingress-job').length,2);assert.equal(x.s.records('exit-assignment').length,2);assert.equal(x.is.db.prepare('SELECT COUNT(*) AS n FROM users').get().n,2);
 // Changing entry topology changes the authority fingerprint; no silent migration.
 const changed=new IngressProvisioning(x.b,{...options,entries:[{server:'new.example.test',port:443}]});t.after(()=>changed.stop());await changed.reconcile();
 assert(changed.list(x.admin).jobs.every(j=>j.state==='review-required'));
});
test('multiple entry configuration rejects duplicate endpoints, downgrade, credentials and unbounded lists',async t=>{
 const x=await fixture(t),base={...x.options,tls:true,sni:'ingress.example.test',entries:[{server:'entry2.example.test',port:443}]};
 for(const patch of [{tls:false},{sni:null},{sni:'127.0.0.1'},{entries:[]},{entries:Array(5).fill({server:'entry2.example.test',port:443})},{entries:[{server:x.options.server,port:x.options.port}]},{entries:[{server:'Entry2.example.test',port:443},{server:'entry2.example.test',port:443}]},{entries:[{server:'entry2.example.test',port:443,password:'must-not-be-accepted'}]},{entries:[{server:'entry2.example.test.',port:443}]},{entries:[{server:'entry2.example.test',port:true}]},{entries:[{server:'entry2.example.test',port:0}]}])assert.throws(()=>new IngressProvisioning(x.b,{...base,...patch}));
 assert.equal(new IngressProvisioning(x.b,base).options.entries.length,1);
});
test('lost grant acknowledgement retries idempotently without rotating credentials or allocating twice',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test');let lose=true;
 x.bridge.control=async(folder,input)=>{const result=await ingressControl(folder,input);if(input.action==='put-user'&&lose){lose=false;throw Error('Lost ack')}return result};
 const first=await x.provision(a);assert.equal(first.state,'pending');assert.equal(x.config(a).exits.length,0);
 const remote=x.is.db.prepare('SELECT username,epoch FROM users').get();assert.equal(remote.epoch,1);
 const again=await x.provision(a);assert.equal(again.id,first.id);assert.equal(again.state,'active');assert.equal(x.is.get(remote.username).epoch,1);assert.equal(x.s.records('exit-assignment').length,1);
 await assert.rejects(()=>x.bridge.provision(x.admin,{licenseId:a.l.id,name:'different',requestKey:'open-'+a.u.id}),/请求编号/);
 const clone=new IngressProvisioning(x.b,x.options);await clone.reconcile();await clone.stop();assert.equal(x.s.records('exit-assignment').length,1);assert.equal(x.is.get(remote.username).epoch,1);
});
test('refund during pending IPC cannot deliver or reactivate an old grant',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test');let refund=false;
 x.bridge.control=async(folder,input)=>{const result=await ingressControl(folder,input);if(input.action==='put-user'&&!refund){refund=true;const r=x.b.requestRefund(a.u,{orderId:a.order.id,reason:'fixture'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'})}return result};
 const job=await x.provision(a);assert.equal(job.state,'stopped');assert.equal(x.s.records('exit-assignment').length,0);assert.equal(x.is.db.prepare('SELECT enabled FROM users').get().enabled,0);
 await x.bridge.reconcile();assert.equal(x.is.db.prepare('SELECT enabled FROM users').get().enabled,0);
});
test('unavailable control leaves revoke pending, lease expires without Business, retry confirms stop',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test'),job=await x.provision(a),p=x.proxy(a),tunnel=await x.tunnel(p);
 x.bridge.control=async()=>{throw Error('offline')};const result=await x.bridge.cancel(x.admin,{id:job.id});assert.equal(result.state,'revoke-pending');assert.equal(result.connections,null);
 assert.equal(x.b.listExits(a.u)[0].network.usage.state,'unknown');assert.equal(x.b.listExits(a.u)[0].network.authority.credentialRevocation,'pending-upstream');
 x.advance(91000);x.ingress.maintain();await closed(tunnel.socket);assert.equal((await x.tunnel(p)).code,407);
 x.bridge.control=ingressControl;await x.bridge.reconcile();assert.equal(x.bridge.list(x.admin).jobs[0].state,'stopped');assert.equal(x.is.get(p.username).enabled,0);
});
test('stale receipts remove only managed exit; fresh authority recovers and keeps usage',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test');await x.provision(a);const p=x.proxy(a);x.is.charge(p.username,'upload',123);
 const self=x.b.saveExit(a.u,{name:'BYO',provider:{proxies:[{name:'BYO',type:'http',server:'127.0.0.1',port:30000}]}});
 x.advance(16000);assert.deepEqual(x.config(a).exits.map(e=>e.id),[self.id]);assert.equal(x.b.listExits(a.u).find(e=>e.source==='managed').network.usage.uploadBytes,null);
 await x.bridge.reconcile();assert.equal(x.config(a).exits.length,2);assert.equal(x.b.listExits(a.u).find(e=>e.source==='managed').network.usage.uploadBytes,123);
});
test('same-plan renewal transfers live credentials and counters; refund then denies actual traffic',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test'),j=await x.provision(a),p=x.proxy(a);x.is.charge(p.username,'upload',77);
 x.s.run('UPDATE licenses SET expires=? WHERE id=?',x.clock()+1000,a.l.id);
 const order=x.b.createOrder(a.u,{planId:'bundle',requestKey:'renew-fixture'});x.b.sandboxPay(a.u,{orderId:order.id,confirmTest:true});const next=x.s.get('SELECT * FROM licenses WHERE order_id=?',order.id);x.advance(next.starts-x.clock()+1);
 await x.bridge.reconcile();assert.equal(x.bridge.list(x.admin).jobs[0].licenseId,next.id);assert.equal(x.proxy(a).password,p.password);assert.equal(x.is.usage(p.username).uploadBytes,77);assert.equal(x.is.get(p.username).epoch,1);assert.equal(x.s.records('exit-assignment').length,1);
 const live=await x.tunnel(p);assert.equal(live.code,200);const r=x.b.requestRefund(a.u,{orderId:order.id,reason:'fixture'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'});await x.bridge.reconcile();await closed(live.socket);assert.equal((await x.tunnel(p)).code,407);assert.equal(x.bridge.get(j.id).data.state,'stopped');
});
test('unknown policy cannot silently provision unlimited service; explicit confirmation is required',async t=>{
 const x=await fixture(t,{policy:{overage:'notify',existingConnections:'disconnect'}}),a=x.customer('alice@example.test');await assert.rejects(()=>x.provision(a),/明确确认/);assert.equal(x.is.db.prepare('SELECT COUNT(*) AS n FROM users').get().n,0);
 const j=await x.bridge.provision(x.admin,{licenseId:a.l.id,name:'explicit fixture',requestKey:'explicit-fixture',confirmUnspecifiedLimits:true});assert.equal(j.state,'active');assert.equal(x.is.status(x.proxy(a).username).policy.monthlyBytes,null);
 await assert.rejects(()=>x.bridge.provision(a.u,{licenseId:a.l.id,name:'bad',requestKey:'bad-fixture'}),/管理员/);
 assert.throws(()=>new IngressProvisioning(x.b,{...x.options,server:'public.example.test'}),/TLS/);
});
test('operator disable, delete and credential rotation are never silently undone',async t=>{
 for(const action of ['disable','delete','rotate']){
  const x=await fixture(t),a=x.customer(action+'@example.test'),j=await x.provision(a),p=x.proxy(a);
  if(action==='disable')x.is.disable(p.username);
  if(action==='delete')x.is.db.prepare('DELETE FROM users WHERE username=?').run(p.username);
  if(action==='rotate')x.is.setUser({username:p.username,password:'new-operator-credential-54321',expectedRevision:x.is.get(p.username).revision});
  await x.bridge.reconcile();assert.equal(x.config(a).exits.length,0);assert.equal(x.bridge.get(j.id).data.cancelled,true);assert.equal((await x.tunnel(p)).code,407);await x.bridge.reconcile();assert(!x.is.get(p.username)?.enabled);
 }
});
test('immutable ownership binding and stale revision reject replay; endpoint changes cannot migrate a user',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test'),j=await x.provision(a),p=x.proxy(a),prior=x.is.status(p.username);
 assert.throws(()=>x.is.setUser({username:p.username,binding:'cl_'+'a'.repeat(64),expectedRevision:prior.revision}),/binding/);
 x.is.disable(p.username);assert.throws(()=>x.is.setUser({username:p.username,expectedRevision:prior.revision}),/Stale/);
 const other=new IngressProvisioning(x.b,{...x.options,port:x.options.port+1});await other.reconcile();await other.stop();assert.equal(x.bridge.get(j.id).data.state,'review-required');assert.equal(x.is.get(p.username).enabled,0);
});
test('explicit grace rejects new traffic immediately and reports draining until existing connection closes',async t=>{
 const x=await fixture(t,{policy:{monthlyBytes:1000000,rateMbps:10,connections:4,overage:'suspend',existingConnections:'grace',graceSeconds:1}}),a=x.customer('alice@example.test'),j=await x.provision(a),p=x.proxy(a),live=await x.tunnel(p);
 const result=await x.bridge.cancel(x.admin,{id:j.id});assert.equal(result.state,'draining');assert.equal(result.connections,1);assert.equal((await x.tunnel(p)).code,407);assert.equal(await echo(live.socket,'grace'),'grace');x.advance(1001);x.ingress.maintain();await closed(live.socket);await x.bridge.reconcile();assert.equal(x.bridge.get(j.id).data.state,'stopped');
});


test('authenticated HTTP provision, status and refund routes drive the real executor',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test'),operator=x.customer('operator@example.test');
 x.s.run("UPDATE users SET role='admin' WHERE id=?",operator.u.id);
 const app=createServer({folder:x.s.folder,port:0,ingressOptions:x.options,requireAuthority:false});await new Promise(r=>app.server.listen(0,'127.0.0.1',r));
 t.after(async()=>{release?.();await new Promise(r=>app.server.close(r));await app.ingress.stop();app.store.close()});
 const base='http://127.0.0.1:'+app.server.address().port;
 async function call(path,body,token){const r=await fetch(base+'/api'+path,{signal:AbortSignal.timeout(5000),method:body===undefined?'GET':'POST',headers:{'Content-Type':'application/json',...(token?{Authorization:'Bearer '+token}:{})},body:body===undefined?undefined:JSON.stringify(body)});return {status:r.status,...await r.json()}}
 const admin=(await call('/login',{email:operator.u.email,password})).data.token,user=(await call('/login',{email:a.u.email,password})).data.token;
 assert.equal((await call('/admin/ingress',undefined)).status,401);assert.equal((await call('/admin/ingress/provision',{licenseId:a.l.id,name:'fixture',requestKey:'http-provision'},user)).status,403);
 let release;const blocked=new Promise(r=>release=r),control=app.ingress.control;app.ingress.control=async(...args)=>{await blocked;return control(...args)};
 t.after(()=>release());
 const grant=await call('/admin/ingress/provision',{licenseId:a.l.id,name:'fixture',requestKey:'http-provision'},admin);assert.equal(grant.status,200);assert.equal(grant.data.state,'pending');
 const unrelated=await call('/orders',{planId:'bundle',requestKey:'controller-pending-order'},user);assert.equal(unrelated.status,200);
 release();await new Promise(r=>setImmediate(r));await app.ingress.reconcile();
 const envelope=(await call('/device/config',undefined,a.device.deviceToken)).data,p=JSON.parse(Buffer.from(envelope.payload,'base64')).exits[0].provider.proxies[0],live=await x.tunnel(p);assert.equal(live.code,200);
 const r=await call('/refunds',{orderId:a.order.id,reason:'fixture'},user);assert.equal(r.status,200);const decision=await call('/admin/refunds',{refundId:r.data.id,approve:true,reason:'fixture'},admin);assert.equal(decision.status,200);assert.equal(decision.data.state,'revoking');
 assert.equal((await call('/admin/refunds/revocation/status',{refundId:r.data.id},user)).status,403);
 assert.equal((await call('/admin/refunds/revocation/confirm',{refundId:r.data.id,resourceId:grant.data.id,confirmTest:true,evidence:'cannot bypass real executor receipt'},admin)).status,409);
 await app.ingress.reconcile();await closed(live.socket);assert.equal((await x.tunnel(p)).code,407);assert.equal((await call('/admin/ingress',undefined,admin)).data.jobs[0].state,'stopped');assert.equal((await call('/admin/refunds/revocation/status',{refundId:r.data.id},admin)).data.state,'approved');
});
test('allocation failure rolls back stock and queues remote credential recovery',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test'),original=x.b.managedExits.assign;
 x.b.managedExits.assign=()=>{throw Error('fixture allocation failure')};
 const j=await x.provision(a);assert.equal(j.desiredActive,false);assert.equal(x.s.records('exit-stock').length,0);assert.equal(x.s.records('exit-assignment').length,0);assert.equal(x.is.db.prepare('SELECT enabled FROM users').get().enabled,0);
 x.b.managedExits.assign=original;await x.bridge.reconcile();assert.equal(x.bridge.get(j.id).data.state,'stopped');assert.equal(x.s.records('exit-assignment').length,0);
});
test('suspension and short entitlement expiry revoke real connections without touching other users',async t=>{
 const x=await fixture(t),a=x.customer('alice@example.test'),b=x.customer('bob@example.test');await x.provision(a);await x.provision(b);const ap=x.proxy(a),bp=x.proxy(b),live=await x.tunnel(ap),other=await x.tunnel(bp);
 x.b.setUser(x.admin,{userId:a.u.id,disabled:true});await x.bridge.reconcile();await closed(live.socket);assert.equal((await x.tunnel(ap)).code,407);assert.equal(await echo(other.socket,'still active'),'still active');
 x.s.run('UPDATE licenses SET expires=? WHERE id=?',x.clock()+1000,b.l.id);await x.bridge.reconcile();x.advance(1001);x.ingress.maintain();await closed(other.socket);assert.equal((await x.tunnel(bp)).code,407);
});

test('twelve delayed real grants renew concurrently; cancellation before late acknowledgement wins',async t=>{
 const x=await fixture(t),customers=Array.from({length:12},(_,i)=>x.customer('capacity-'+i+'@example.test'));
 let active=0,maximum=0,cancelled=false;const byUser=new Set();
 x.bridge.control=async(folder,input)=>{
   const username=input.username??input.user.username;assert(!byUser.has(username));byUser.add(username);maximum=Math.max(maximum,++active);
   try{
     await new Promise(r=>setTimeout(r,20));const value=await ingressControl(folder,input);
     if(input.action==='put-user'&&!cancelled){cancelled=true;const job=x.s.records('ingress-job').find(r=>r.data.username===username);await x.bridge.cancel(x.admin,{id:job.id},{wait:false})}
     return value;
   }finally{byUser.delete(username);active--}
 };
 for(const who of customers)await x.bridge.provision(x.admin,{licenseId:who.l.id,name:'并发隔离测试',requestKey:'capacity-'+who.u.id},{wait:false});
 await x.bridge.reconcile();assert.equal(maximum,6);
 const jobs=x.bridge.list(x.admin).jobs;assert.equal(jobs.filter(j=>j.state==='active').length,11);assert.equal(jobs.filter(j=>j.state==='stopped').length,1);
 assert.equal(x.s.records('exit-assignment').length,11);assert.equal(x.is.db.prepare('SELECT COUNT(*) n FROM users WHERE enabled=1').get().n,11);
 x.advance(40000);await x.bridge.reconcile();
 for(const row of x.is.db.prepare('SELECT * FROM users WHERE enabled=1').all()){assert.equal(row.expires,x.clock()+90000);assert.equal(row.epoch,1)}
});

test('refund waits through controller outage and restart, freezes approved value and credits wallet exactly once',async t=>{
 const x=await fixture(t),a=x.customer('refund-outage@example.test',{wallet:true}),j=await x.provision(a),p=x.proxy(a),live=await x.tunnel(p),balance=x.b.balance(a.u.id);
 const r=x.b.requestRefund(a.u,{orderId:a.order.id,reason:'fixture refund'}),approved=x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'approved fixture'});
 assert.equal(approved.state,'revoking');assert.equal(x.b.balance(a.u.id),balance);assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',a.order.id).state,'paid');assert.throws(()=>x.b.deviceAuth(a.device.deviceToken));
 assert.equal(x.b.requestRefund(a.u,{orderId:a.order.id,reason:'duplicate'}).id,r.id);assert.deepEqual(x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'retry'}),approved);assert.throws(()=>x.b.reviewRefund(x.admin,{refundId:r.id,approve:false,reason:'late reject'}),/撤权/);
 x.bridge.control=async()=>{throw Error('private-controller-error')};await x.bridge.reconcile();assert.equal(x.s.recordByID('refund',r.id).data.state,'revoking');assert.equal(x.b.balance(a.u.id),balance);
 assert.throws(()=>x.b.commerce.confirmRefundRevocation(x.admin,{refundId:r.id,resourceId:j.id,confirmTest:true,evidence:'fake operator proof must never bypass ingress'}),/真实停用回执/);
 await x.bridge.stop();x.advance(2*86400000);x.ingress.maintain();await closed(live.socket);
 const store=new Store(x.s.folder),b=new Business(store,{clock:x.clock}),resumed=new IngressProvisioning(b,x.options);
 try{await resumed.reconcile();await resumed.reconcile();assert.equal(b.balance(a.u.id),balance+approved.amount);assert.equal(store.recordByID('refund',r.id).data.state,'approved');assert.equal(store.get('SELECT state FROM orders WHERE id=?',a.order.id).state,'refunded');assert.equal(store.get("SELECT COUNT(*) n FROM ledger WHERE order_id=? AND kind='purchase-refund'",a.order.id).n,1)}finally{await resumed.stop();store.close()}
 assert.equal((await x.tunnel(p)).code,407);assert.equal(x.b.reviewRefund(x.admin,{refundId:r.id,approve:true}).amount,approved.amount);
 const safe=JSON.stringify(x.b.me(a.u));for(const secret of [p.password,p.username,'private-controller-error'])assert(!safe.includes(secret));
});
test('refund stays uncredited while real connection drains; another user remains connected',async t=>{
 const x=await fixture(t,{policy:{monthlyBytes:1000000,rateMbps:10,connections:4,overage:'suspend',existingConnections:'grace',graceSeconds:1}}),a=x.customer('grace-refund@example.test',{wallet:true}),b=x.customer('unaffected@example.test');
 await x.provision(a);await x.provision(b);const p=x.proxy(a),live=await x.tunnel(p),other=await x.tunnel(x.proxy(b)),balance=x.b.balance(a.u.id);
 const r=x.b.requestRefund(a.u,{orderId:a.order.id,reason:'fixture'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'});await x.bridge.reconcile();
 const status=x.b.commerce.revocation.status(x.admin,{refundId:r.id});assert.equal(status.resources[0].state,'draining');assert.equal(status.resources[0].connections,1);assert.equal(x.b.balance(a.u.id),balance);assert.equal((await x.tunnel(p)).code,407);assert.equal(await echo(other.socket,'unaffected'),'unaffected');
 x.advance(1001);x.ingress.maintain();await closed(live.socket);await x.bridge.reconcile();assert.equal(x.s.recordByID('refund',r.id).data.state,'approved');assert.equal(x.b.balance(a.u.id),balance+r.amount);
});
test('missing, cross-user, stale and future receipts cannot authorize refund settlement',async t=>{
 const x=await fixture(t),a=x.customer('proof-a@example.test',{wallet:true}),b=x.customer('proof-b@example.test'),j=await x.provision(a);await x.provision(b);
 const r=x.b.requestRefund(a.u,{orderId:a.order.id,reason:'fixture'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'});
 // Obtain a valid stopped receipt without running the settlement scheduler.
 await x.bridge.sync(j.id);const valid=x.bridge.get(j.id).data;assert(x.b.commerce.revocation.ready(x.s.recordByID('refund',r.id)));
 const variants=[{receipt:null},{checkedAt:x.clock()-15001},{checkedAt:x.clock()+1},{receipt:{...valid.receipt,username:x.proxy(b).username}},{receipt:{...valid.receipt,connections:1}},{receipt:{...valid.receipt,enabled:true}},{fingerprint:'changed-control-identity'}];
 for(const mutation of variants){x.bridge.patch(j.id,{...valid,...mutation});x.b.commerce.settleReadyRefunds();assert.equal(x.s.recordByID('refund',r.id).data.state,'revoking')}
 x.bridge.patch(j.id,valid);x.b.commerce.settleReadyRefunds();assert.equal(x.s.recordByID('refund',r.id).data.state,'approved');
 const snapshot=x.b.commerce.revocation.status(x.admin,{refundId:r.id});x.advance(20000);assert.deepEqual(x.b.commerce.revocation.status(x.admin,{refundId:r.id}),snapshot);
});
test('settlement rollback retains pending refund and retries ledger, notice and ticket atomically',async t=>{
 const x=await fixture(t),a=x.customer('rollback@example.test',{wallet:true});await x.provision(a);const balance=x.b.balance(a.u.id),r=x.b.requestRefund(a.u,{orderId:a.order.id,reason:'fixture'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'});
 const finish=x.b.afterSales.orderRefunded;x.b.afterSales.orderRefunded=()=>{throw Error('sensitive-fixture-failure')};await x.bridge.reconcile();assert.equal(x.s.recordByID('refund',r.id).data.state,'revoking');assert.equal(x.b.balance(a.u.id),balance);assert.equal(x.s.get('SELECT state FROM orders WHERE id=?',a.order.id).state,'paid');assert(!JSON.stringify(x.b.me(a.u)).includes('sensitive-fixture-failure'));
 x.b.afterSales.orderRefunded=finish;await x.bridge.reconcile();await x.bridge.reconcile();assert.equal(x.b.balance(a.u.id),balance+r.amount);assert.equal(x.s.get("SELECT COUNT(*) n FROM ledger WHERE order_id=? AND kind='purchase-refund'",a.order.id).n,1);assert.equal(x.s.all("SELECT * FROM audit WHERE action='refund.review' AND target=?",r.id).length,1);
});
test('mixed owned and third-party exits require both evidence paths; BYO is not an operator resource',async t=>{
 const x=await fixture(t);x.b.plan(x.admin,{...x.b.plans().find(p=>p.id==='bundle'),managedExitSlots:2});const a=x.customer('mixed@example.test',{wallet:true}),b=x.customer('foreign@example.test');await x.provision(a);
 const stock=x.b.managedExits.save(x.admin,{testOnly:true,name:'第三方代管线路',expectedIPv4:'203.0.113.8',provider:{proxies:[{name:'third-party',type:'http',server:'127.0.0.1',port:30000,username:'fixture',password:'third-party-secret'}]}}),assigned=x.b.managedExits.assign(x.admin,{stockId:stock.id,generation:stock.generation,licenseId:a.l.id});
 const byo=x.b.saveExit(a.u,{name:'BYO',provider:{proxies:[{name:'BYO',type:'http',server:'127.0.0.1',port:30001}]}}),r=x.b.requestRefund(a.u,{orderId:a.order.id,reason:'fixture'});x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'});await x.bridge.reconcile();
 assert.equal(x.s.recordByID('refund',r.id).data.state,'revoking');const status=x.b.commerce.revocation.status(x.admin,{refundId:r.id});assert.equal(status.resources.length,2);assert(status.resources.find(v=>v.kind==='ingress').ready);assert.equal(x.s.recordByID('exit',byo.id).data.active,true);
 const evidence={refundId:r.id,resourceId:assigned.assignmentId,evidence:'TEST supplier record confirms original credential disabled and all old connections closed',confirmTest:true};
 assert.throws(()=>x.b.commerce.confirmRefundRevocation(b.u,evidence),/管理员/);assert.throws(()=>x.b.commerce.confirmRefundRevocation(x.admin,{...evidence,confirmTest:false}),/确认/);
 assert.equal(x.b.commerce.confirmRefundRevocation(x.admin,evidence).state,'approved');assert.equal(x.b.commerce.confirmRefundRevocation(x.admin,evidence).state,'approved');assert.equal(x.b.commerce.revocation.status(x.admin,{refundId:r.id}).resources.find(v=>v.kind==='manual').source,'operator-attestation');
 assert(!JSON.stringify(x.b.me(a.u)).includes('third-party-secret'));
});
test('cancel before first grant proves absence; uncertain undelivered grant obtains a disabled receipt, never active recreation',async t=>{
 for(const attempted of [false,true]){
  const x=await fixture(t),a=x.customer('pending-'+attempted+'@example.test',{wallet:true});
  if(attempted)x.bridge.control=async(folder,input)=>{if(input.action==='put-user')throw Error('request lost before server');return ingressControl(folder,input)};
  const j=await x.bridge.provision(x.admin,{licenseId:a.l.id,name:'pending fixture',requestKey:'pending-fixture-'+attempted},{wait:attempted});
  const r=x.b.requestRefund(a.u,{orderId:a.order.id,reason:'fixture'});assert.equal(x.b.reviewRefund(x.admin,{refundId:r.id,approve:true,reason:'fixture'}).state,'revoking');
  assert.equal(x.s.records('refund').length,1);assert.equal(x.s.records('refund-revocation').length,1);
  x.bridge.control=ingressControl;await x.bridge.reconcile();assert.equal(x.s.recordByID('refund',r.id).data.state,'approved');assert.equal(x.s.records('exit-assignment').length,0);
  const evidence=x.b.commerce.revocation.status(x.admin,{refundId:r.id}).resources[0];assert.equal(evidence.state,attempted?'confirmed':'never-granted');
  const user=x.is.get(x.bridge.get(j.id).data.username);if(attempted)assert.equal(user.enabled,0);else assert.equal(user,null);
 }
});
test('refund of predecessor does not cancel a paid successor after assignment migration but before worker refresh',async t=>{
 const x=await fixture(t);x.b.plan(x.admin,{...x.b.plans().find(p=>p.id==='bundle'),refundPolicy:'full'});
 const a=x.customer('predecessor@example.test'),job=await x.provision(a),proxy=x.proxy(a);
 x.s.run('UPDATE licenses SET expires=? WHERE id=?',x.clock()+1000,a.l.id);
 const nextOrder=x.b.createOrder(a.u,{planId:'bundle',requestKey:'successor-order'});x.b.sandboxPay(a.u,{orderId:nextOrder.id,confirmTest:true});const next=x.s.get('SELECT * FROM licenses WHERE order_id=?',nextOrder.id);
 x.advance(next.starts-x.clock()+1);x.b.reconcileRenewals(a.u.id);
 assert.equal(x.bridge.get(job.id).data.licenseId,a.l.id);assert.equal(x.s.recordByID('exit-assignment',job.assignmentId).data.licenseId,next.id);
 const refund=x.b.requestRefund(a.u,{orderId:a.order.id,reason:'old full-policy fixture'});assert.equal(x.b.reviewRefund(x.admin,{refundId:refund.id,approve:true,reason:'fixture'}).state,'approved');
 assert.equal(x.bridge.get(job.id).data.cancelled,false);assert.equal(x.b.commerce.revocation.get(refund.id),null);await x.bridge.reconcile();assert.equal(x.proxy(a).password,proxy.password);assert.equal((await x.tunnel(proxy)).code,200);
});
