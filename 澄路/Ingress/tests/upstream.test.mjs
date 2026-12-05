import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import {once} from 'node:events';
import {setTimeout as delay} from 'node:timers/promises';
import {mkdtempSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {createIngress,publicIPv4} from '../src/server.mjs';
import {createFixedUpstream} from '../src/upstream.mjs';
import {IngressStore} from '../src/store.mjs';
import {createTargetDiagnostics} from '../src/diagnostics.mjs';
import {fixedUpstreamFixture} from './helpers/fixed-upstream.mjs';

async function fixture(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-upstream-')),relay=await fixedUpstreamFixture(folder),store=new IngressStore(join(folder,'store')),sockets=new Set();
 let hits=0;const target=net.createServer({allowHalfOpen:true},s=>{hits++;sockets.add(s);s.on('error',()=>{});s.on('close',()=>sockets.delete(s));s.pipe(s)});await new Promise(r=>target.listen(0,'127.0.0.1',r));relay.targets.add(target.address().port);
 for(const name of ['alice','bob'])store.setUser({username:name,password:'synthetic-'+name+'-device-credential',policy:{connections:2,monthlyBytes:100000,rateMbps:100}});
 const ingress=createIngress({store,egressIPv4:'127.0.0.1',allowLoopbackTargets:true,upstream:relay.config,maintenanceMs:20});await ingress.listen();
 t.after(async()=>{await ingress.close();await relay.close();for(const s of sockets)s.destroy();await new Promise(r=>target.close(r));store.close();rmSync(folder,{recursive:true,force:true})});
 const tunnel=(name='alice')=>new Promise((resolve,reject)=>{const req=http.request({host:'127.0.0.1',port:ingress.server.address().port,method:'CONNECT',path:'127.0.0.1:'+target.address().port,agent:false,headers:{'Proxy-Authorization':'Basic '+Buffer.from(name+':synthetic-'+name+'-device-credential').toString('base64')}});req.on('error',reject);req.setTimeout(2000,()=>req.destroy(Error('Fixture deadline')));req.on('connect',(res,socket)=>{sockets.add(socket);socket.on('error',()=>{});resolve({code:res.statusCode,socket})});req.end()});
 const echo=async(socket,body)=>{const read=once(socket,'data');socket.write(body);return (await read)[0].toString()};
 return {folder,relay,store,target,ingress,tunnel,echo,hits:()=>hits};
}
test('real chained TLS CONNECT retains per-user authority, actual payload metering and revocation',async t=>{
 const x=await fixture(t),a=await x.tunnel(),b=await x.tunnel('bob');assert.equal(a.code,200);assert.equal(b.code,200);
 assert.equal(await x.echo(a.socket,'alice'),'alice');assert.equal(await x.echo(b.socket,'bob'),'bob');
 assert.equal(x.store.usage('alice').uploadBytes,5);assert.equal(x.store.usage('alice').downloadBytes,5);
 assert.equal(x.store.usage('bob').uploadBytes,3);assert(x.relay.requests.every(r=>r.authMatches));
 assert.equal(x.ingress.status('alice').diagnostics.entryExit.state,'upstream-connected');
 const before=x.hits();const ended=once(a.socket,'close');x.store.disable('alice');x.ingress.maintain();await ended;
 assert.equal((await x.tunnel()).code,407);assert.equal(x.hits(),before);assert.equal(await x.echo(b.socket,'still'),'still');
 const serialized=JSON.stringify(x.ingress.status('bob'));for(const secret of [x.relay.config.password,x.relay.config.username,'synthetic-bob-device-credential'])assert(!serialized.includes(secret));
});
test('upstream refusal, redirect and connection loss fail closed while direct target remains reachable',async t=>{
 const x=await fixture(t);for(const code of [407,302,503]){x.relay.set(code);await assert.rejects(x.tunnel());assert.equal(x.hits(),0);assert.equal(x.ingress.status('alice').diagnostics.entryExit.state,'upstream-denied')}
 assert.equal(x.ingress.status('alice').counters.targetConnectFailures,0);assert.equal(x.ingress.status('alice').counters.upstreamConnectFailures,3);
 x.relay.set(200);const a=await x.tunnel();assert.equal(await x.echo(a.socket,'ok'),'ok');const ended=once(a.socket,'close');x.relay.disconnect();await ended;
 x.relay.set(407);await assert.rejects(x.tunnel());assert.equal(x.hits(),1);
 const direct=net.connect(x.target.address().port,'127.0.0.1');await once(direct,'connect');assert.equal(await x.echo(direct,'reachable'),'reachable');direct.destroy();assert.equal(x.hits(),2,'target reachable; denied upstream never silently used it');
});
test('fixed endpoint validation, TLS identity, deadline and cancellation never release credentials to an untrusted peer',async t=>{
 const x=await fixture(t),base={config:x.relay.config,egressIPv4:'127.0.0.1',publicIPv4,allowLoopback:true};
 const recursive=createFixedUpstream(base);await assert.rejects(recursive.open(x.relay.config.host,x.relay.config.port),/cannot tunnel to itself/);recursive.close();assert.equal(x.relay.requests.length,0);
 for(const change of [{host:'::1'},{host:'10.0.0.1'},{port:0},{servername:'x\r\nHost:evil'},{username:'a:b'},{password:'SECRET\n'},{rejectUnauthorized:false}])assert.throws(()=>createFixedUpstream({...base,config:{...base.config,...change}}));
 assert.throws(()=>createFixedUpstream({...base,allowLoopback:false}));
 for(const change of [{servername:'wrong.example'},{ca:'invalid'}]){const r=createFixedUpstream({...base,config:{...base.config,...change}});await assert.rejects(r.open('127.0.0.1',x.target.address().port));assert.equal(r.snapshot().state,'upstream-tls-failed');r.close()}
 assert.equal(x.relay.requests.length,0);assert.equal(x.hits(),0);
 x.relay.set(200,true);const r=createFixedUpstream({...base,timeoutMs:60});await assert.rejects(r.open('127.0.0.1',x.target.address().port));assert.equal(r.snapshot().state,'upstream-timeout');
 const prior=r.snapshot(),abort=new AbortController(),pending=r.open('127.0.0.1',x.target.address().port,{signal:abort.signal});abort.abort();await assert.rejects(pending);assert.deepEqual(r.snapshot(),prior);r.close();await delay(20);x.relay.release();await delay(20);assert.equal(x.hits(),0);
});
test('revocation during delayed upstream handshake cannot resurrect the connection',async t=>{
 const x=await fixture(t);x.relay.set(200,true);const request=x.tunnel();const rejected=assert.rejects(request);
 for(let i=0;i<100&&!x.relay.requests.length;i++)await delay(5);assert.equal(x.relay.requests.length,1);
 x.store.disable('alice');x.ingress.maintain();await rejected;await delay(20);x.relay.release();await delay(20);
 assert.equal(x.ingress.status('alice').connections,0);assert.equal(x.hits(),0);
});
test('Claude synthetic probe travels through the same fixed TLS relay and distinguishes upstream failure',async t=>{
 const x=await fixture(t),seen=[];const target=https.createServer(x.relay.tls,(req,res)=>{seen.push({url:req.url,method:req.method,headers:req.headers});res.writeHead(403);res.end()});await new Promise(r=>target.listen(0,'127.0.0.1',r));x.relay.targets.add(target.address().port);
 const relay=createFixedUpstream({config:x.relay.config,egressIPv4:'127.0.0.1',publicIPv4,allowLoopback:true}),probe=createTargetDiagnostics({enabled:true,egressIPv4:'127.0.0.1',publicIPv4,upstream:relay,fixture:{ca:x.relay.ca,port:target.address().port,timeoutMs:1000}});
 try{
  await probe.run();assert.equal(probe.snapshot().state,'http-denied');assert.equal(probe.snapshot().httpStatus,403);assert.equal(relay.snapshot().state,'upstream-connected');assert.equal(seen.length,1);assert.equal(seen[0].method,'HEAD');assert.equal(seen[0].url,'/login');assert.equal(seen[0].headers['proxy-authorization'],undefined);assert.equal(seen[0].headers.cookie,undefined);
  const badTarget=createTargetDiagnostics({enabled:true,egressIPv4:'127.0.0.1',publicIPv4,upstream:relay,fixture:{ca:'invalid',port:target.address().port,timeoutMs:1000}});
  try{await badTarget.run();assert.equal(badTarget.snapshot().state,'tls-failed');assert.equal(relay.snapshot().state,'upstream-connected')}finally{await badTarget.close()}
  x.relay.set(407);await probe.run();assert.equal(probe.snapshot().state,'upstream-unavailable');assert.equal(relay.snapshot().state,'upstream-denied');assert.equal(seen.length,1);assert.equal(x.store.usage('alice').uploadBytes,0);
  x.relay.set(200,true);await probe.run();assert.equal(probe.snapshot().state,'upstream-unavailable');assert.equal(relay.snapshot().state,'upstream-timeout');assert.equal(seen.length,1);
 }finally{await probe.close();relay.close();target.closeAllConnections();await new Promise(r=>target.close(r))}
});
