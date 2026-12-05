import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {mkdtempSync,writeFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import {IngressStore} from '../src/store.mjs';
import {createIngress} from '../src/server.mjs';
import {fixedUpstreamFixture} from './helpers/fixed-upstream.mjs';

for(const chained of [false,true])test('bundled Mihomo '+(chained?'through fixed TLS upstream':'direct executor')+' uses ingress credentials and cannot fall back after revocation',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-ingress-core-')),store=new IngressStore(join(folder,'db'));
 const password='core-integration-synthetic-credential';store.setUser({username:'core-user',password,policy:{connections:4}});
 const relay=chained?await fixedUpstreamFixture(folder):null;
 const ingress=createIngress({store,egressIPv4:'127.0.0.1',allowLoopbackTargets:true,upstream:relay?.config});await ingress.listen();
 let hits=0;const destination=http.createServer((_req,res)=>{hits++;res.writeHead(200,{'Content-Length':'7','Connection':'close'});res.end('fixture')});await new Promise(r=>destination.listen(0,'127.0.0.1',r));relay?.targets.add(destination.address().port);
 const reservation=net.createServer();await new Promise(r=>reservation.listen(0,'127.0.0.1',r));const port=reservation.address().port;await new Promise(r=>reservation.close(r));
 const config=join(folder,'config.json');writeFileSync(config,JSON.stringify({'mixed-port':port,'bind-address':'127.0.0.1','allow-lan':false,ipv6:false,mode:'rule','log-level':'silent','geo-auto-update':false,'find-process-mode':'off',dns:{enable:false},proxies:[{name:'managed',type:'http',server:'127.0.0.1',port:ingress.server.address().port,username:'core-user',password}],rules:['MATCH,managed']}),{mode:0o600});
 const core=spawn(resolve('Resources/mihomo'),['-d',folder,'-f',config],{stdio:'ignore'});
 t.after(async()=>{if(core.exitCode===null){core.kill('SIGTERM');await Promise.race([once(core,'exit'),delay(2000)]);if(core.exitCode===null){core.kill('SIGKILL');await once(core,'exit')}}await ingress.close();await relay?.close();destination.closeAllConnections();await new Promise(r=>destination.close(r));store.close();rmSync(folder,{recursive:true,force:true})});
 let ready=false;for(let i=0;i<50;i++){if(core.exitCode!==null)throw Error('Mihomo startup failed');ready=await new Promise(r=>{const s=net.connect(port,'127.0.0.1');s.once('connect',()=>{s.destroy();r(true)});s.once('error',()=>r(false))});if(ready)break;await delay(50)}assert(ready);
 const request=()=>new Promise((resolve,reject)=>{const req=http.request({host:'127.0.0.1',port,path:'http://127.0.0.1:'+destination.address().port+'/',headers:{Host:'127.0.0.1:'+destination.address().port},agent:false},res=>{let body='';res.on('data',b=>body+=b);res.on('end',()=>resolve({status:res.statusCode,body}));res.on('error',reject)});req.setTimeout(4000,()=>req.destroy(Error('Timed out')));req.on('error',reject);req.end()});
 const result=await request();assert.equal(result.status,200);assert.equal(result.body,'fixture');assert.equal(hits,1);assert(store.usage('core-user').uploadBytes>0);assert(store.usage('core-user').downloadBytes>0);
 let expectedHits=1;if(relay){relay.set(407);const stopped=await request().catch(()=>({status:0}));assert.notEqual(stopped.status,200);assert.equal(hits,1);relay.set(200);assert.equal((await request()).status,200);expectedHits=2;assert.equal(hits,expectedHits)}
 store.disable('core-user');ingress.maintain();const denied=await request().catch(()=>({status:0}));assert.notEqual(denied.status,200);assert.equal(hits,expectedHits,'reachable target must not be reached directly after ingress rejects credentials');
});
