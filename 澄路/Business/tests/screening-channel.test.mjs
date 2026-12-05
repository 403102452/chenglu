import test from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID,createPublicKey,generateKeyPairSync,diffieHellman,hkdfSync,createCipheriv,randomBytes,verify} from 'node:crypto';
import {mkdtempSync,writeFileSync,readFileSync,rmSync,existsSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {execFileSync,execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {Store,hash} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {ClaudeCoverage} from '../src/claude-coverage.mjs';
import {ScreeningChannel} from '../src/screening-channel.mjs';
import {createServer} from '../src/server.mjs';
const proxy={port:12345,credential:'scan:11111111-1111-1111-1111-111111111111'};
const good={success:true,fraud_score:10,tor:false,active_tor:false,recent_abuse:false,bot_status:false,proxy:true,vpn:true,country_code:'US',request_id:'isolated'};
function setup(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-screening-channel-')),s=new Store(folder);let now=Date.now();const b=new Business(s,{clock:()=>now});
 t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});
 const u=b.createUser({email:'channel@example.test',password:'Channel-fixture-password-42'}),admin=s.get("SELECT * FROM users WHERE role='admin'");b.accept(u,{version:b.agreement,accepted:true});
 b.inventory(admin,{label:'Fixture',username:'fixture',password:'fixture',testOnly:true});const order=b.createOrder(u,{planId:'bundle',requestKey:'fixture'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});
 const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),device=b.activate(u,{code:b.revealCode(u,license.id).code,installation:'channel-fixture',name:'Fixture',platform:'macos'});
 let calls=0;const c=new ClaudeCoverage(b,{fetcher:async()=>{throw Error('direct fetch forbidden')},proxyFetcher:async(url,options,p)=>{calls++;assert.equal(url.origin,'https://ipqualityscore.com');assert.deepEqual(p,proxy);assert(options.signal);return Response.json(good)},evidenceMode:'fixture'});c.reputation.configure(admin,{apiKey:'isolated-ipqs-fixture-123456'});
 const channel=new ScreeningChannel(b,c),payload={deviceToken:device.deviceToken,ip:'8.8.8.8',sourceDigest:hash('fixture'),reportId:randomUUID(),proxy};
 return {folder,s,b,c,channel,payload,device,u,calls:()=>calls,advance:ms=>now+=ms};
}
function decode(e){return JSON.parse(Buffer.from(e.payload,'base64'))}
function seal(challenge,payload){
 const c=decode(challenge),pair=generateKeyPairSync('x25519'),peer=createPublicKey({key:Buffer.concat([Buffer.from('302a300506032b656e032100','hex'),Buffer.from(c.publicKey,'base64')]),format:'der',type:'spki'});
 const shared=diffieHellman({privateKey:pair.privateKey,publicKey:peer}),key=Buffer.from(hkdfSync('sha256',shared,Buffer.from(c.id),Buffer.from('chenglu-screening-channel-v1'),32)),nonce=randomBytes(12),cipher=createCipheriv('aes-256-gcm',key,nonce);cipher.setAAD(Buffer.from(c.id));const data=Buffer.concat([cipher.update(JSON.stringify(payload)),cipher.final()]);
 return {id:c.id,publicKey:pair.publicKey.export({type:'spki',format:'der'}).subarray(12).toString('base64'),box:Buffer.concat([nonce,data,cipher.getAuthTag()]).toString('base64')};
}
test('signed one-use screening channel keeps token and proxy credential out of plaintext API and storage',async t=>{
 const x=setup(t),challenge=x.channel.start({nonce:randomUUID()});assert(verify(null,Buffer.from(challenge.payload,'base64'),x.s.keys.publicKey,Buffer.from(challenge.signature,'base64')));
 const sealed=seal(challenge,x.payload);assert(!JSON.stringify(sealed).includes(x.device.deviceToken));assert(!JSON.stringify(sealed).includes(proxy.credential));
 const receipt=decode(await x.channel.finish(sealed));assert.equal(receipt.verdict,'passed');assert.equal(receipt.evidenceMode,'fixture');assert.equal(receipt.reportId,x.payload.reportId);assert.equal(x.calls(),1);
 await assert.rejects(x.channel.finish(sealed),/已过期或已使用/);
 assert(!JSON.stringify(x.s.records('claude-screen')).includes(proxy.credential));assert(!JSON.stringify(x.s.all('SELECT * FROM audit')).includes(proxy.credential));assert(!JSON.stringify(receipt).includes('isolated-ipqs-fixture'));
});
test('Swift validates Node gateway proof and Node decrypts Swift X25519/HKDF/AES-GCM envelope',async t=>{
 const x=setup(t),nonce=randomUUID(),challenge=x.channel.start({nonce});
 writeFileSync(join(x.folder,'context.json'),JSON.stringify({publicKeyPEM:x.s.keys.publicKey,nonce}),{mode:0o600});writeFileSync(join(x.folder,'challenge.json'),JSON.stringify(challenge),{mode:0o600});writeFileSync(join(x.folder,'payload.json'),JSON.stringify(x.payload),{mode:0o600});
 const binary=resolve('.build/local-screening-channel-tests');assert(existsSync(binary),'compile Swift channel tests before running');
 assert.equal(execFileSync(binary,[x.folder],{encoding:'utf8'}).trim(),'sealed');const sealed=JSON.parse(readFileSync(join(x.folder,'sealed.json')));
 assert.equal(decode(await x.channel.finish(sealed)).verdict,'passed');assert.equal(x.calls(),1);
 const forged={...challenge,signature:Buffer.alloc(64).toString('base64')};writeFileSync(join(x.folder,'challenge.json'),JSON.stringify(forged));rmSync(join(x.folder,'sealed.json'));
 assert.equal(execFileSync(binary,[x.folder],{encoding:'utf8'}).trim(),'rejected');assert(!existsSync(join(x.folder,'sealed.json')));
});
test('tampered, expired, wrong-device and malformed proxy channels never invoke IPQS',async t=>{
 const x=setup(t);let challenge=x.channel.start({nonce:randomUUID()}),bad=seal(challenge,x.payload);const bytes=Buffer.from(bad.box,'base64');bytes[20]^=1;bad.box=bytes.toString('base64');await assert.rejects(x.channel.finish(bad));await assert.rejects(x.channel.finish(bad));
 challenge=x.channel.start({nonce:randomUUID()});const expired=seal(challenge,x.payload);x.advance(30001);await assert.rejects(x.channel.finish(expired),/已过期/);
 for(const change of [{deviceToken:'a'.repeat(43)},{proxy:{...proxy,host:'external.example'}},{proxy:{...proxy,port:443}},{proxy:{...proxy,credential:'bad\r\nHeader:x'}}])await assert.rejects(x.channel.finish(seal(x.channel.start({nonce:randomUUID()}),{...x.payload,...change})));
 assert.equal(x.calls(),0);
});
test('device revocation while protected query is pending prevents receipt delivery',async t=>{
 const x=setup(t);x.c.reputation.proxyFetcher=async()=>{x.b.unbind(x.u,x.device.deviceId);return Response.json(good)};
 await assert.rejects(x.channel.finish(seal(x.channel.start({nonce:randomUUID()}),x.payload)),/凭据无效/);assert.equal(x.s.records('claude-screen').length,0);
});
test('unknown reputation or broken proxy never falls back to direct fetch',async t=>{
 const x=setup(t);let direct=0;x.c.reputation.fetcher=async()=>{direct++;return Response.json(good)};x.c.reputation.proxyFetcher=async()=>{throw Error('disconnected')};
 assert.equal(decode(await x.channel.finish(seal(x.channel.start({nonce:randomUUID()}),x.payload))).verdict,'unknown');assert.equal(direct,0);
});
test('challenge capacity is bounded and expires without storing private keys on disk',t=>{
 const x=setup(t);for(let i=0;i<32;i++)x.channel.start({nonce:randomUUID()});assert.throws(()=>x.channel.start({nonce:randomUUID()}),/繁忙/);x.advance(30001);assert(x.channel.start({nonce:randomUUID()}));assert.equal(x.channel.pending.size,1);assert.equal(x.s.records('screening-channel').length,0);
});
test('HTTP channel rejects browser origins and never sends plaintext credentials to another route',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-screening-http-')),app=createServer({folder});await new Promise(r=>app.server.listen(0,'127.0.0.1',r));
 t.after(async()=>{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const origin='http://127.0.0.1:'+app.server.address().port,path=origin+'/api/device/screening-channel/start';
 assert.equal((await (await fetch(origin+'/api/health')).json()).data.screeningChannel,'encrypted-v1');
 const post=headers=>fetch(path,{method:'POST',headers:{'Content-Type':'application/json',...headers},body:JSON.stringify({nonce:randomUUID()})});
 assert.equal((await post({})).status,200);assert.equal((await post({Origin:origin})).status,403);assert.equal((await post({'Sec-Fetch-Site':'same-origin'})).status,403);
});

test('HTTP start and finish deliver signed receipt through sealed credentials, with replay rejected',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-screening-http-flow-'));let queries=0;
 const app=createServer({folder,coverageOptions:{evidenceMode:'fixture',fetcher:async()=>{throw Error('no direct path')},proxyFetcher:async(_url,_options,p)=>{queries++;assert.deepEqual(p,proxy);return Response.json(good)}}});
 await new Promise(r=>app.server.listen(0,'127.0.0.1',r));
 t.after(async()=>{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const b=app.business,s=app.store,u=b.createUser({email:'http-channel@example.test',password:'Http-channel-password-42'}),admin=s.get("SELECT * FROM users WHERE role='admin'");b.accept(u,{version:b.agreement,accepted:true});
 b.inventory(admin,{label:'Fixture',username:'fixture',password:'fixture',testOnly:true});const order=b.createOrder(u,{planId:'bundle',requestKey:'http-fixture'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});
 const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),device=b.activate(u,{code:b.revealCode(u,license.id).code,installation:'http-channel-fixture',name:'Fixture',platform:'macos'});
 // Configure the same encrypted settings shape via the actual Reputation service.
 const localCoverage=new ClaudeCoverage(b);localCoverage.reputation.configure(admin,{apiKey:'http-isolated-key-12345'});
 const origin='http://127.0.0.1:'+app.server.address().port;
 const post=async(path,body)=>{const r=await fetch(origin+'/api/device/screening-channel/'+path,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});return {status:r.status,body:await r.json()}};
 const start=await post('start',{nonce:randomUUID()});assert.equal(start.status,200);const payload={deviceToken:device.deviceToken,ip:'8.8.8.8',sourceDigest:hash('http-fixture'),reportId:randomUUID(),proxy},box=seal(start.body.data,payload);
 const result=await post('finish',box);assert.equal(result.status,200);const receipt=decode(result.body.data);assert.equal(receipt.deviceId,device.deviceId);assert.equal(receipt.reportId,payload.reportId);assert.equal(receipt.verdict,'passed');assert.equal(receipt.evidenceMode,'fixture');assert.equal(queries,1);
 assert.equal((await post('finish',box)).status,409);assert(!JSON.stringify(result).includes(device.deviceToken));assert(!JSON.stringify(result).includes(proxy.credential));
 const reportID=randomUUID();writeFileSync(join(folder,'exchange.json'),JSON.stringify({origin,context:{origin:'http://127.0.0.1:19443',publicKeyPEM:s.keys.publicKey,deviceID:device.deviceId,deviceToken:device.deviceToken,localSandbox:true},report:{id:reportID,schema:1,profileID:randomUUID(),sourceDigest:payload.sourceDigest,target:'claude',measuredAt:0,results:[]}}),{mode:0o600});
 const exchange=await promisify(execFile)(resolve('.build/local-screening-channel-tests'),['--exchange',folder],{timeout:10000});assert.equal(exchange.stdout.trim(),'fixture exchange verified, connection not admitted');

});
