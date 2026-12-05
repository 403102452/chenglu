import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import tls from 'node:tls';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import {certificates} from './helpers/certificates.mjs';
import {createEntryRelay,relayConfiguration} from '../src/entry-relay.mjs';
import {IngressStore} from '../src/store.mjs';
import {createIngress} from '../src/server.mjs';

const password='relay-synthetic-credential-12345';let certFolder,cert;
before(()=>{certFolder=mkdtempSync(join(tmpdir(),'chenglu-relay-ca-'));const c=certificates(certFolder);cert={key:readFileSync(c.file('server.key')),cert:readFileSync(c.file('server.pem')),ca:readFileSync(c.file('ca.pem'))}});
after(()=>rmSync(certFolder,{recursive:true,force:true}));
async function fixture(t){
  const folder=mkdtempSync(join(tmpdir(),'chenglu-relay-')),store=new IngressStore(folder),clients=new Set();
  const target=net.createServer(s=>{clients.add(s);s.on('close',()=>clients.delete(s));s.on('error',()=>{});s.pipe(s)});
  await new Promise(r=>target.listen(0,'127.0.0.1',r));
  const ingress=createIngress({store,tls:cert,egressIPv4:'127.0.0.1',allowLoopbackTargets:true,maintenanceMs:20});await ingress.listen();
  const relays=[0,1].map(()=>createEntryRelay({port:0,backendIPv4:'127.0.0.1',backendPort:ingress.server.address().port}));
  for(const relay of relays)await relay.listen();
  t.after(async()=>{for(const s of clients)s.destroy();for(const relay of relays)await relay.close();await ingress.close();await new Promise(r=>target.close(r));store.close();rmSync(folder,{recursive:true,force:true})});
  const user=(username,policy={})=>store.setUser({username,password,policy,expectedRevision:store.get(username)?.revision??0});
  async function tunnel(index,username,{ca=cert.ca,servername='ingress.test'}={}){
    const socket=tls.connect({host:'127.0.0.1',port:relays[index].server.address().port,ca,servername});clients.add(socket);socket.on('error',()=>{});socket.on('close',()=>clients.delete(socket));
    await new Promise((r,j)=>{socket.once('secureConnect',r);socket.once('error',j);socket.setTimeout(3000,()=>socket.destroy(Error('Fixture TLS deadline')))});
    socket.setTimeout(0);
    const response=await new Promise((r,j)=>{
      let b='';const timer=setTimeout(()=>{cleanup();j(Error('Fixture CONNECT deadline'))},3000);
      function cleanup(){clearTimeout(timer);socket.off('data',data);socket.off('close',closed)}
      function data(part){b+=part.toString();if(b.includes('\r\n\r\n')){cleanup();r(b)}}
      function closed(){cleanup();j(Error('Fixture CONNECT closed'))}
      socket.on('data',data);socket.once('close',closed);
      const destination='127.0.0.1:'+target.address().port;
      socket.write(`CONNECT ${destination} HTTP/1.1\r\nHost: ${destination}\r\nProxy-Authorization: Basic ${Buffer.from(username+':'+password).toString('base64')}\r\n\r\n`);
    });return {socket,response};
  }
  return {store,ingress,relays,user,tunnel};
}
function echo(socket,bytes){bytes=Buffer.from(bytes);return new Promise((r,j)=>{let b=Buffer.alloc(0);const timer=setTimeout(()=>{cleanup();j(Error('Fixture echo deadline'))},5000);function cleanup(){clearTimeout(timer);socket.off('data',data);socket.off('close',closed)}function data(part){b=Buffer.concat([b,part]);if(b.length>=bytes.length){cleanup();r(b)}}function closed(){cleanup();j(Error('Fixture echo closed'))}socket.on('data',data);socket.once('close',closed);socket.write(bytes)})}
async function closed(socket){if(socket.destroyed)return;await new Promise((r,j)=>{const timer=setTimeout(()=>j(Error('Fixture still connected')),2000);socket.once('close',()=>{clearTimeout(timer);r()})})}

test('two TLS entries share one authoritative connection cap and preserve other users',async t=>{
  const x=await fixture(t);x.user('alice',{connections:1});x.user('bob',{connections:1});
  const a=await x.tunnel(0,'alice');assert.match(a.response,/200/);assert.match((await x.tunnel(1,'alice')).response,/429/);
  const b=await x.tunnel(1,'bob');assert.match(b.response,/200/);assert.equal(x.ingress.status('alice').connections,1);
  a.socket.destroy();await delay(60);assert.match((await x.tunnel(1,'alice')).response,/200/);assert.equal((await echo(b.socket,'other')).toString(),'other');
});
test('aggregate quota survives switching entries and rejects all entries at exhaustion',async t=>{
  const x=await fixture(t);x.user('alice',{monthlyBytes:16});
  const a=await x.tunnel(0,'alice'),b=await x.tunnel(1,'alice');
  await echo(a.socket,'abcd');await echo(b.socket,'efgh');await closed(a.socket);await closed(b.socket);
  assert.equal(x.store.usage('alice').uploadBytes,8);assert.equal(x.store.usage('alice').downloadBytes,8);
  for(const i of [0,1])assert.match((await x.tunnel(i,'alice')).response,/403/);
  assert.equal(x.ingress.status('alice').source,'ingress-authoritative');
});
test('per-user rate budget is shared across entry relays and both directions',async t=>{
  const x=await fixture(t);x.user('alice',{rateMbps:1});const a=await x.tunnel(0,'alice'),b=await x.tunnel(1,'alice'),bytes=Buffer.alloc(32768,97),start=Date.now();
  const results=await Promise.all([echo(a.socket,bytes),echo(b.socket,bytes)]);
  assert(results.every(v=>v.equals(bytes)));assert(Date.now()-start>=950,'two entries must not double the per-user rate');
});
test('revoke closes every entry for that user without disrupting another user',async t=>{
  const x=await fixture(t);x.user('alice');x.user('bob');const a=await x.tunnel(0,'alice'),aa=await x.tunnel(1,'alice'),b=await x.tunnel(1,'bob');
  x.store.disable('alice');await Promise.all([closed(a.socket),closed(aa.socket)]);
  for(const i of [0,1])assert.match((await x.tunnel(i,'alice')).response,/407/);
  assert.equal((await echo(b.socket,'still-up')).toString(),'still-up');
  const records=JSON.stringify(x.store.db.prepare('SELECT * FROM events').all());assert(!records.includes(password));assert(!records.includes('still-up'));
});
test('relay failure permits explicit same-executor switch without resetting usage',async t=>{
  const x=await fixture(t);x.user('alice');const a=await x.tunnel(0,'alice');await echo(a.socket,'abc');await x.relays[0].close();await closed(a.socket);
  const b=await x.tunnel(1,'alice');await echo(b.socket,'def');assert.equal(x.store.usage('alice').uploadBytes,6);
  // Meter failure closes all routes, with no direct fallback.
  await x.ingress.close();await closed(b.socket);await assert.rejects(()=>x.tunnel(1,'alice'));
});
test('client validates executor identity end-to-end through each relay',async t=>{
  const x=await fixture(t);x.user('alice');
  await assert.rejects(()=>x.tunnel(0,'alice',{servername:'wrong.example.test'}),/Hostname|altnames|certificate/i);
  await assert.rejects(()=>x.tunnel(1,'alice',{ca:[]}));assert.equal(x.store.usage('alice').uploadBytes,0);
  assert.match((await x.tunnel(1,'alice')).response,/200/);
});
test('relay refuses plaintext before backend connect and bounds pending clients',async t=>{
  let backendConnections=0;const target=net.createServer(s=>{backendConnections++;s.on('error',()=>{});s.destroy()});await new Promise(r=>target.listen(0,'127.0.0.1',r));
  const relay=createEntryRelay({port:0,backendIPv4:'127.0.0.1',backendPort:target.address().port,maxConnections:1,prefaceTimeoutMs:300});await relay.listen();
  const clients=[];t.after(async()=>{for(const s of clients)s.destroy();await relay.close();await new Promise(r=>target.close(r))});
  async function connect(){const s=net.connect(relay.server.address().port,'127.0.0.1');clients.push(s);s.on('error',()=>{});await new Promise(r=>s.once('connect',r));return s}
  const plain=await connect();plain.write('CONNECT example.test:443 HTTP/1.1\r\n\r\n');await closed(plain);assert.equal(backendConnections,0);
  const slow=await connect();slow.write(Buffer.from([22]));const extra=await connect();await closed(extra);assert.equal(relay.connections,1);await closed(slow);assert.equal(relay.connections,0);assert.equal(backendConnections,0);
});
test('fixed relay configuration has no destination, DNS, TLS bypass or fallback options',()=>{
  const base={host:'127.0.0.1',port:8443,backendIPv4:'127.0.0.1',backendPort:9443};
  assert.equal(relayConfiguration(base).backendPort,9443);
  for(const patch of [{backendIPv4:'example.test'},{backendIPv4:'::1'},{backendIPv4:'0.0.0.0'},{backendIPv4:'224.0.0.1'},{port:0},{backendPort:0},{maxConnections:0},{directFallback:true},{rejectUnauthorized:false},{connectTimeoutMs:Infinity},{backendPort:9443.5}])assert.throws(()=>relayConfiguration({...base,...patch}));
});
test('relay refuses loops to its own listener',async()=>{
  const portServer=net.createServer();await new Promise(r=>portServer.listen(0,'127.0.0.1',r));const port=portServer.address().port;await new Promise(r=>portServer.close(r));
  const relay=createEntryRelay({port,backendIPv4:'127.0.0.1',backendPort:port});await assert.rejects(()=>relay.listen(),/itself/);assert.equal(relay.server.listening,false);
});
