import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {randomBytes} from 'node:crypto';
import {mkdtempSync,writeFileSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import {IngressStore} from '../src/store.mjs';
import {createIngress} from '../src/server.mjs';
import {createEntryRelay} from '../src/entry-relay.mjs';
import {certificates} from './helpers/certificates.mjs';
import {fixedUpstreamFixture} from './helpers/fixed-upstream.mjs';

for(const chained of [false,true])test('bundled Mihomo TLS entries '+(chained?'with fixed TLS exit':'with same-host exit')+' preserve global selection, identity, usage and revoke',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-entry-core-')),c=certificates(folder),store=new IngressStore(join(folder,'db'));
 const password='entry-core-synthetic-credential';store.setUser({username:'core-user',password,policy:{connections:4}});
 const fixed=chained?await fixedUpstreamFixture(folder):null;
 const ingress=createIngress({store,upstream:fixed?.config,tls:{key:readFileSync(c.file('server.key')),cert:Buffer.concat([readFileSync(c.file('server.pem')),readFileSync(c.file('ca.pem'))])},egressIPv4:'127.0.0.1',allowLoopbackTargets:true});await ingress.listen();
 const entries=[0,1].map(()=>createEntryRelay({port:0,backendIPv4:'127.0.0.1',backendPort:ingress.server.address().port}));for(const e of entries)await e.listen();
 let hits=0;const destination=http.createServer((_req,res)=>{hits++;res.writeHead(200,{'Content-Length':'7','Connection':'close'});res.end('fixture')});await new Promise(r=>destination.listen(0,'127.0.0.1',r));fixed?.targets.add(destination.address().port);
 async function reserve(){const s=net.createServer();await new Promise(r=>s.listen(0,'127.0.0.1',r));return s}
 const reservations=[await reserve(),await reserve()],ports=reservations.map(s=>s.address().port);for(const s of reservations)await new Promise(r=>s.close(r));
 const [port,controller]=ports,secret=randomBytes(24).toString('hex'),config=join(folder,'config.json');
 const proxies=entries.map((e,i)=>({name:'entry-'+(i+1),type:'http',server:'127.0.0.1',port:e.server.address().port,username:'core-user',password,tls:true,sni:'ingress.test','skip-cert-verify':false,fingerprint:c.pin('ca')}));
 proxies.push({...proxies[1],name:'wrong-identity',sni:'wrong.example.test'});
 // Pin the fixture CA (not the leaf): bundled Mihomo validates chain + SNI.
 // This is disposable process-local test trust, never a system CA installation.
 writeFileSync(config,JSON.stringify({'mixed-port':port,'external-controller':'127.0.0.1:'+controller,secret,'bind-address':'127.0.0.1','allow-lan':false,ipv6:false,mode:'global','log-level':'silent','geo-auto-update':false,'find-process-mode':'off',dns:{enable:false},proxies,'proxy-groups':[{name:'GLOBAL',type:'select',proxies:proxies.map(p=>p.name)}]}),{mode:0o600});
 const core=spawn(resolve('Resources/mihomo'),['-d',folder,'-f',config],{stdio:'ignore'});
 t.after(async()=>{if(core.exitCode===null){core.kill('SIGTERM');await Promise.race([once(core,'exit'),delay(2000)]);if(core.exitCode===null){core.kill('SIGKILL');await once(core,'exit')}}for(const e of entries)await e.close();await ingress.close();await fixed?.close();destination.closeAllConnections();await new Promise(r=>destination.close(r));store.close();rmSync(folder,{recursive:true,force:true})});
 let ready=false;for(let i=0;i<60;i++){if(core.exitCode!==null)throw Error('Mihomo fixture startup failed');ready=await new Promise(r=>{const s=net.connect(controller,'127.0.0.1');s.once('connect',()=>{s.destroy();r(true)});s.once('error',()=>r(false))});if(ready)break;await delay(50)}assert(ready);
 const request=()=>new Promise((r,j)=>{const req=http.request({host:'127.0.0.1',port,path:'http://127.0.0.1:'+destination.address().port+'/',headers:{Host:'127.0.0.1:'+destination.address().port},agent:false},res=>{let body='';res.on('data',b=>body+=b);res.on('end',()=>r({status:res.statusCode,body}));res.on('error',j)});req.setTimeout(4000,()=>req.destroy(Error('Fixture deadline')));req.on('error',j);req.end()});
 const select=async name=>{const r=await fetch(`http://127.0.0.1:${controller}/proxies/GLOBAL`,{method:'PUT',headers:{Authorization:'Bearer '+secret,'Content-Type':'application/json'},body:JSON.stringify({name}),signal:AbortSignal.timeout(3000)});assert.equal(r.status,204)};
 await select('wrong-identity');assert.notEqual((await request().catch(()=>({status:0}))).status,200);assert.equal(hits,0,'CA pin must still enforce SNI');
 await select('entry-1');assert.equal((await request()).status,200);const first=store.usage('core-user');assert(first.uploadBytes>0&&first.downloadBytes>0);assert.equal(hits,1);
 await entries[0].close();const denied=await request().catch(()=>({status:0}));assert.notEqual(denied.status,200);assert.equal(hits,1,'dead entry must not cause direct egress');
 await select('entry-2');assert.equal((await request()).status,200);assert.equal(hits,2);if(fixed){assert(fixed.requests.length>=2);assert(fixed.requests.every(r=>r.authMatches))}assert(store.usage('core-user').uploadBytes>first.uploadBytes);assert(store.usage('core-user').downloadBytes>first.downloadBytes);
 store.disable('core-user');ingress.maintain();assert.notEqual((await request().catch(()=>({status:0}))).status,200);assert.equal(hits,2,'revoked credentials cannot reach target directly');
});
