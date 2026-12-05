import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import https from 'node:https';
import {execFileSync} from 'node:child_process';
import {mkdtempSync,rmSync,readFileSync,statSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import {IngressStore} from '../src/store.mjs';
import {createIngress} from '../src/server.mjs';
import {control,listenControl} from '../src/control.mjs';

const password='synthetic-ingress-credential-12345';
async function fixture(t,options={}){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-ingress-')),store=new IngressStore(folder),clients=new Set();
 const target=net.createServer({allowHalfOpen:true},s=>{clients.add(s);s.on('error',()=>{});s.on('close',()=>clients.delete(s));s.pipe(s)});
 await new Promise(r=>target.listen(0,'127.0.0.1',r));
 const ingress=createIngress({store,egressIPv4:'127.0.0.1',allowLoopbackTargets:true,maintenanceMs:25,...options});await ingress.listen();
 t.after(async()=>{await ingress.close();for(const s of clients)s.destroy();await new Promise(r=>target.close(r));store.close();rmSync(folder,{recursive:true,force:true})});
 function user(username,policy={},extra={}){return store.setUser({username,password,policy,expectedRevision:store.get(username)?.revision??0,...extra})}
 async function tunnel(username,secret=password,destination='127.0.0.1:'+target.address().port){
  const socket=net.connect(ingress.server.address().port,'127.0.0.1');socket.on('error',()=>{});t.after(()=>socket.destroy());
  await new Promise((r,j)=>{socket.once('connect',r);socket.once('error',j)});
  socket.write('CONNECT '+destination+' HTTP/1.1\r\nHost: '+destination+'\r\nProxy-Authorization: Basic '+Buffer.from(username+':'+secret).toString('base64')+'\r\n\r\n');
  const response=await new Promise((resolve,reject)=>{let b=Buffer.alloc(0);const timer=setTimeout(()=>{cleanup();reject(Error('Handshake timeout'))},3000);function cleanup(){clearTimeout(timer);socket.off('data',onData);socket.off('close',onClose)}function onData(part){b=Buffer.concat([b,part]);if(b.includes('\r\n\r\n')){cleanup();resolve(b.toString())}}function onClose(){cleanup();resolve('closed')}socket.on('data',onData);socket.once('close',onClose)});
  return {socket,response};
 }
 return {store,ingress,user,tunnel,folder,target};
}
async function echo(socket,value){return new Promise((resolve,reject)=>{let got=Buffer.alloc(0);const wanted=Buffer.from(value),timer=setTimeout(()=>{cleanup();reject(Error('Echo timeout'))},4000);function cleanup(){clearTimeout(timer);socket.off('data',data);socket.off('close',close)}function close(){cleanup();reject(Error('Closed before echo'))}function data(b){got=Buffer.concat([got,b]);if(got.length>=wanted.length){cleanup();resolve(got)}}socket.on('data',data);socket.once('close',close);socket.write(wanted)})}
async function closed(socket){if(socket.destroyed)return;await new Promise((r,j)=>{const timer=setTimeout(()=>j(Error('Socket remained open')),2000);socket.once('close',()=>{clearTimeout(timer);r()})})}

test('real TCP payload is authenticated, metered per user and never recorded as content',async t=>{
 const x=await fixture(t);x.user('alice');x.user('bob');
 const bad=await x.tunnel('alice','incorrect');assert.match(bad.response,/407/);
 const a=await x.tunnel('alice'),b=await x.tunnel('bob');assert.match(a.response,/200/);assert.match(b.response,/200/);
 assert.equal((await echo(a.socket,'secret-conversation-fixture')).toString(),'secret-conversation-fixture');await echo(b.socket,'abc');
 assert.equal(x.ingress.status('alice').usage.uploadBytes,27);assert.equal(x.ingress.status('alice').usage.downloadBytes,27);assert.equal(x.ingress.status('bob').usage.uploadBytes,3);
 const events=JSON.stringify(x.store.db.prepare('SELECT * FROM events').all());assert(!events.includes(password));assert(!events.includes('secret-conversation'));assert(!events.includes('127.0.0.1'));
 assert.equal(x.ingress.status('alice').source,'ingress-authoritative');
});
test('disable denies new connections and disconnects only selected user, including idle sockets',async t=>{
 const x=await fixture(t);x.user('alice');x.user('bob');const a=await x.tunnel('alice'),b=await x.tunnel('bob');
 x.store.disable('alice');await closed(a.socket);assert.match((await x.tunnel('alice')).response,/407/);assert.equal((await echo(b.socket,'still-up')).toString(),'still-up');assert.equal(x.ingress.status('alice').connections,0);
});
test('expiry applies to live sockets without client polling and rotation closes old sessions',async t=>{
 const x=await fixture(t);x.user('alice',{}, {expires:Date.now()+300});const a=await x.tunnel('alice');assert.match(a.response,/200/);await closed(a.socket);assert.match((await x.tunnel('alice')).response,/407/);
 x.user('alice');const next=await x.tunnel('alice');x.store.setUser({username:'alice',password:'rotated-synthetic-credential-54321',expectedRevision:x.store.get('alice').revision});await closed(next.socket);assert.match((await x.tunnel('alice')).response,/407/);
});
test('finite grace preserves existing connection briefly but immediately rejects new connection',async t=>{
 const x=await fixture(t);x.user('alice',{existingConnections:'grace',graceSeconds:1});const a=await x.tunnel('alice');x.store.disable('alice');assert.match((await x.tunnel('alice')).response,/407/);assert.equal((await echo(a.socket,'grace')).toString(),'grace');await closed(a.socket);
});
test('connection slots include handshakes and are released on close; user isolation holds',async t=>{
 const x=await fixture(t);x.user('alice',{connections:1});x.user('bob',{connections:1});const a=await x.tunnel('alice');assert.match((await x.tunnel('alice')).response,/429/);assert.match((await x.tunnel('bob')).response,/200/);
 a.socket.destroy();await delay(50);assert.match((await x.tunnel('alice')).response,/200/);
});
test('quota is server authoritative, persisted and cannot be reset by new connections',async t=>{
 const x=await fixture(t);x.user('alice',{monthlyBytes:8});const a=await x.tunnel('alice');await echo(a.socket,'1234');assert.equal(x.store.usage('alice').uploadBytes+x.store.usage('alice').downloadBytes,8);
 assert.match((await x.tunnel('alice')).response,/403/);a.socket.write('more');await closed(a.socket);
 const second=new IngressStore(x.folder);try{assert.equal(second.usage('alice').uploadBytes+second.usage('alice').downloadBytes,8)}finally{second.close()}
});
test('notify-only quota is explicitly different from suspension',async t=>{
 const x=await fixture(t);x.user('alice',{monthlyBytes:2,overage:'notify'});const a=await x.tunnel('alice');assert.equal((await echo(a.socket,'longer')).length,6);assert.equal(x.store.usage('alice').downloadBytes,6);
});
test('rate limit aggregates both directions instead of multiplying with connections',async t=>{
 const x=await fixture(t);x.user('alice',{rateMbps:1});const a=await x.tunnel('alice'),b=await x.tunnel('alice'),bytes=Buffer.alloc(32768,97),start=Date.now();
 const data=await Promise.all([echo(a.socket,bytes),echo(b.socket,bytes)]);assert(data.every(v=>v.equals(bytes)));assert(Date.now()-start>=950,'aggregate 131072 bytes at 1 Mbps cannot finish faster than 1s');
});
test('private/IPv6 destinations and plaintext public listener are rejected',async t=>{
 const x=await fixture(t,{allowLoopbackTargets:false});x.user('alice');assert.equal((await x.tunnel('alice')).response,'closed');assert.match((await x.tunnel('alice',password,'[::1]:443')).response,/400/);assert.equal(x.ingress.status('alice').counters.targetConnectFailures,0);
 assert.throws(()=>createIngress({store:x.store,host:'0.0.0.0',egressIPv4:'127.0.0.1'}),/TLS/);
 assert.equal(x.ingress.status('alice').diagnostics.exitTarget.state,'unknown');
});
test('second executor sharing DB cannot bypass concurrent connection limits',async t=>{
 const x=await fixture(t);const duplicate=createIngress({store:x.store,egressIPv4:'127.0.0.1'});await assert.rejects(()=>duplicate.listen(),/EEXIST/);assert(x.ingress.server.listening);
});

test('owner-only control socket changes live authority and reports remaining connections',async t=>{
 const x=await fixture(t),local=await listenControl(x.ingress);t.after(()=>local.close());
 assert.equal(statSync(local.path).mode&0o777,0o600);
 const status=await control(x.folder,{action:'put-user',user:{username:'operator-test',password,policy:{connections:1}}});assert.equal(status.connections,0);assert(!JSON.stringify(status).includes(password));
 const a=await x.tunnel('operator-test');assert.equal((await control(x.folder,{action:'status',username:'operator-test'})).connections,1);
 const stopped=await control(x.folder,{action:'disable',username:'operator-test'});assert.equal(stopped.connections,0);assert.equal(stopped.accessState,'disabled-or-expired');await closed(a.socket);
 await assert.rejects(()=>control(x.folder,{action:'unknown',username:'operator-test'}),/rejected/);
});
test('TLS tunnel validates a trusted certificate and carries authenticated traffic',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-ingress-cert-'));t.after(()=>rmSync(folder,{recursive:true,force:true}));
 const key=join(folder,'key.pem'),cert=join(folder,'cert.pem');
 execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-nodes','-keyout',key,'-out',cert,'-days','1','-subj','/CN=localhost','-addext','subjectAltName=DNS:localhost'],{stdio:'ignore'});
 const certificate=readFileSync(cert),x=await fixture(t,{tls:{key:readFileSync(key),cert:certificate,minVersion:'TLSv1.2'}});x.user('alice');
 const request=ca=>new Promise((resolve,reject)=>{const req=https.request({host:'127.0.0.1',port:x.ingress.server.address().port,servername:'localhost',ca,method:'CONNECT',path:'127.0.0.1:'+x.target.address().port,agent:false,headers:{'Proxy-Authorization':'Basic '+Buffer.from('alice:'+password).toString('base64')}});req.on('connect',(res,socket)=>resolve({res,socket}));req.on('error',reject);req.end()});
 await assert.rejects(()=>request(undefined));const a=await request(certificate);t.after(()=>a.socket.destroy());assert.equal(a.res.statusCode,200);assert.equal((await echo(a.socket,'tls-data')).toString(),'tls-data');
});
test('meter persists across executor restart, month rollover is UTC, rejected update is atomic',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-ingress-ledger-'));let now=Date.parse('2026-11-30T23:59:59Z');let store=new IngressStore(folder,{clock:()=>now});
 t.after(()=>{store.close();rmSync(folder,{recursive:true,force:true})});store.setUser({username:'alice',password,policy:{monthlyBytes:10}});assert(store.charge('alice','upload',10));
 assert.throws(()=>store.setUser({username:'alice',password:'short',policy:{}}));assert.equal(store.status('alice').policy.monthlyBytes,10);store.close();store=new IngressStore(folder,{clock:()=>now});assert.equal(store.usage('alice').uploadBytes,10);assert.equal(store.charge('alice','download',1),false);
 now+=2000;assert.equal(store.usage('alice').period,'2026-12');assert.equal(store.usage('alice').uploadBytes,0);assert(store.charge('alice','download',1));
});
test('revocation during DNS handshake cannot acquire an established-session grace period',async t=>{
 let release,started;const waiting=new Promise(r=>started=r),gate=new Promise(r=>release=r);const x=await fixture(t,{lookup:async()=>{started();await gate;return [{address:'127.0.0.1'}]}});
 x.user('alice',{existingConnections:'grace',graceSeconds:30});const pending=x.tunnel('alice',password,'fixture.example:'+x.target.address().port);await waiting;x.store.disable('alice');release();assert.equal((await pending).response,'closed');assert.equal(x.ingress.status('alice').connections,0);assert.equal(x.ingress.status('alice').counters.targetConnectFailures,0);
});

test('stale grant cannot reactivate a revoked user and an explicit current revision can renew',async t=>{
 const x=await fixture(t);const original=x.user('alice');const stopped=x.store.disable('alice');
 assert.throws(()=>x.store.setUser({username:'alice',password,expectedRevision:original.revision}),/Stale/);assert.equal(x.store.status('alice').effective,false);
 x.store.setUser({username:'alice',expectedRevision:stopped.revision,policy:{connections:2}});assert.equal(x.store.status('alice').effective,true);
 assert.throws(()=>x.store.setUser({username:'alice',expectedRevision:x.store.get('alice').revision,policy:{connection:4}}),/Unknown/);
});
