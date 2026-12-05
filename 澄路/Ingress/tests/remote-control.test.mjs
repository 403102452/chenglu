import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {fileURLToPath} from 'node:url';
import test from 'node:test';
import assert from 'node:assert/strict';
import https from 'node:https';
import {mkdtempSync,mkdirSync,rmSync,readFileSync,writeFileSync,chmodSync,symlinkSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {IngressStore} from '../src/store.mjs';
import {createIngress} from '../src/server.mjs';
import {listenControl} from '../src/control.mjs';
import {listenRemoteControl,remoteConfiguration} from '../src/remote-control.mjs';
import {ingressControl,remoteControlConfiguration} from '../../Business/src/ingress-client.mjs';
import {certificates} from './helpers/certificates.mjs';

async function fixture(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-mtls-')),keys=join(folder,'keys');mkdirSync(keys,{mode:0o700});const cert=certificates(keys),store=new IngressStore(join(folder,'data'));
 const ingress=createIngress({store,egressIPv4:'127.0.0.1'});await ingress.listen();const local=await listenControl(ingress);
 const config={dataDirectory:store.folder,host:'127.0.0.1',port:0,tls:{ca:cert.file('ca.pem'),cert:cert.file('server.pem'),key:cert.file('server.key')},clientCertificateSHA256:[cert.pin('client')]};
 const remote=await listenRemoteControl(config),client={...cert.client,port:remote.server.address().port};
 t.after(async()=>{await remote.close();await local.close();await ingress.close();store.close();rmSync(folder,{recursive:true,force:true})});
 const user={username:'cl_fixture',binding:'cl_'+'a'.repeat(64),password:'unique-remote-synthetic-credential-123456',enabled:true,expires:Date.now()+90000,expectedRevision:0,policy:{monthlyBytes:10000,rateMbps:10,connections:2,overage:'suspend',existingConnections:'disconnect'}};
 return {folder,cert,store,ingress,local,remote,client,config,user};
}
function raw(x,{certificate='client',method='POST',path='/control',body='{}',origin,ca=true}={}){
 return new Promise((resolve,reject)=>{
  const req=https.request({host:'127.0.0.1',port:x.client.port,servername:'ingress.test',ca:ca?readFileSync(x.cert.file('ca.pem')):undefined,cert:certificate?readFileSync(x.cert.file(certificate+'.pem')):undefined,key:certificate?readFileSync(x.cert.file(certificate+'.key')):undefined,minVersion:'TLSv1.3',rejectUnauthorized:true,agent:false,method,path,headers:{'Content-Type':'application/json',...(origin?{Origin:origin}:{})}},res=>{let s='';res.on('data',b=>s+=b);res.on('end',()=>resolve({status:res.statusCode,body:s}));res.on('error',reject)});req.setTimeout(3000,()=>req.destroy(Error('deadline')));req.on('error',reject);req.end(body);
 });
}
test('pinned mTLS creates, queries and revokes the actual private executor user',async t=>{
 const x=await fixture(t),v=await ingressControl(x.client,{action:'put-user',user:x.user});assert.equal(v.enabled,true);assert.equal(v.binding,x.user.binding);assert.equal(v.listener,true);assert.equal(v.policy.connections,2);
 assert.ok(!JSON.stringify(v).includes(x.user.password));const stopped=await ingressControl(x.client,{action:'disable',username:x.user.username});assert.equal(stopped.enabled,false);assert.equal(stopped.connections,0);
 await assert.rejects(()=>ingressControl(x.client,{action:'put-user',user:x.user}));assert.equal((await ingressControl(x.client,{action:'status',username:x.user.username})).enabled,false);
});
test('missing, unlisted and wrong server identities cannot mutate state',async t=>{
 const x=await fixture(t);await assert.rejects(()=>raw(x,{certificate:null,body:JSON.stringify({action:'put-user',user:x.user})}));
 assert.equal((await raw(x,{certificate:'other',body:JSON.stringify({action:'put-user',user:x.user})})).status,403);
 await assert.rejects(()=>raw(x,{ca:false}));
 for(const mutation of [{serverName:'wrong.test'},{serverCertificateSHA256:'0'.repeat(64)}])await assert.rejects(()=>ingressControl({...x.client,...mutation},{action:'put-user',user:x.user}));
 assert.equal(x.store.get(x.user.username),null);
});
test('control plane rejects other routes, browser origins, extra operations and oversized bodies',async t=>{
 const x=await fixture(t);
 for(const value of [{method:'GET'},{path:'/control?secret=bad'},{origin:'https://elsewhere.test'},{body:JSON.stringify({action:'shell',command:'ignored'})},{body:JSON.stringify({action:'status',username:'anything',path:'/etc/passwd'})},{body:'x'.repeat(8193)}]){
  try{assert.equal((await raw(x,value)).status,400)}catch(e){if(e.code!=='ECONNRESET')throw e}
 }
 assert.equal(x.store.get(x.user.username),null);
});
test('private key permissions, symlinks and missing pins fail before listening or sending',async t=>{
 const x=await fixture(t);chmodSync(x.cert.file('client.key'),0o644);assert.throws(()=>remoteControlConfiguration(x.client));chmodSync(x.cert.file('client.key'),0o600);
 const link=join(x.folder,'link.key');symlinkSync(x.cert.file('client.key'),link);assert.throws(()=>remoteControlConfiguration({...x.client,keyFile:link}));
 assert.throws(()=>remoteConfiguration({...x.config,clientCertificateSHA256:[]}));assert.throws(()=>remoteConfiguration({...x.config,tls:{...x.config.tls,key:link}}));
 assert.throws(()=>remoteControlConfiguration({...x.client,transport:'http'}));assert.throws(()=>remoteControlConfiguration({...x.client,host:'::1'}));
});
test('client refuses redirect and enforces an absolute response deadline',async t=>{
 const x=await fixture(t);let mode='redirect',requests=0;
 const server=https.createServer({cert:readFileSync(x.cert.file('server.pem')),key:readFileSync(x.cert.file('server.key')),ca:readFileSync(x.cert.file('ca.pem')),requestCert:true,rejectUnauthorized:true},(req,res)=>{requests++;req.resume();if(mode==='redirect'){res.writeHead(302,{Location:'https://elsewhere.invalid/'});res.end('{}')}else{res.writeHead(200);const interval=setInterval(()=>res.write(' '),100);res.on('close',()=>clearInterval(interval))}});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));t.after(async()=>{server.closeAllConnections();await new Promise(r=>server.close(r))});const client={...x.client,port:server.address().port};
 await assert.rejects(()=>ingressControl(client,{action:'status',username:'fixture'}));assert.equal(requests,1);
 mode='slow';const start=Date.now();await assert.rejects(()=>ingressControl(client,{action:'status',username:'fixture'}));assert.ok(Date.now()-start<6000);assert.equal(requests,2);
});
test('local business adapter provisions and revokes through mTLS with projected receipts',async t=>{
 const x=await fixture(t);
 const {Store}=await import('../../Business/src/store.mjs'),{Business}=await import('../../Business/src/service.mjs'),{IngressProvisioning}=await import('../../Business/src/ingress-provisioning.mjs'),{deviceNetworkStatus}=await import('../../Business/src/network-status.mjs');
 const s=new Store(join(x.folder,'business')),b=new Business(s),admin=s.get("SELECT * FROM users WHERE role='admin'");
 const bridge=new IngressProvisioning(b,{control:x.client,server:'127.0.0.1',port:x.ingress.server.address().port,expectedIPv4:'203.0.113.7'});
 try{
  b.plan(admin,{...b.plans().find(p=>p.id==='bundle'),managedNetworkPolicy:{monthlyBytes:1000000,rateMbps:10,connections:2,overage:'suspend',existingConnections:'disconnect'}});
  const u=b.createUser({email:'remote-fixture@example.test',password:'fixture-account-password-123456'});b.accept(u,{version:b.agreement,accepted:true});const order=b.createOrder(u,{planId:'bundle',requestKey:'fixture'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id);
  const device=b.activate(u,{code:b.revealCode(u,license.id).code,installation:'remote-fixture',name:'Fixture',platform:'macos'});
  const job=await bridge.provision(admin,{licenseId:license.id,name:'mTLS fixture',requestKey:'remote-fixture-request'});assert.equal(job.state,'active');assert.equal(bridge.list(admin).transport,'pinned-mutual-tls');
  const record=bridge.get(job.id),value=await ingressControl(x.client,{action:'status',username:record.data.username});
  const projected=bridge.validate(record,{...value,password:'DO_NOT_STORE',conversation:'DO_NOT_STORE',usage:{...value.usage,content:'DO_NOT_STORE'}});assert.ok(!JSON.stringify(projected).includes('DO_NOT_STORE'));
  const feed=JSON.parse(Buffer.from(deviceNetworkStatus(b,device.deviceToken,{nonce:'11111111-1111-4111-8111-111111111111'}).payload,'base64'));assert.equal(feed.items[0].authority,'pinned-mutual-tls');assert.equal(feed.items[0].enabled,true);
  await bridge.cancel(admin,{id:job.id});assert.equal(bridge.get(job.id).data.state,'stopped');assert.equal((await ingressControl(x.client,{action:'status',username:record.data.username})).enabled,false);
 }finally{await bridge.stop();s.close()}
});
test('operator CLI starts only the authenticated facade and stopping it leaves ingress intact',async t=>{
 const x=await fixture(t),file=join(x.folder,'remote.json');writeFileSync(file,JSON.stringify(x.config),{mode:0o600});
 const child=spawn(process.execPath,[fileURLToPath(new URL('../src/cli.mjs',import.meta.url)),'remote-control',file],{stdio:['ignore','pipe','pipe']});let stderr='';child.stderr.on('data',b=>stderr+=b);
 t.after(async()=>{if(child.exitCode===null&&child.signalCode===null){child.kill('SIGKILL');await once(child,'exit')}});
 const announced=await new Promise((resolve,reject)=>{let output='';const timer=setTimeout(()=>reject(Error('facade startup timeout')),4000);child.stdout.on('data',b=>{output+=b;if(output.includes('\n')){clearTimeout(timer);try{resolve(JSON.parse(output.trim()))}catch(e){reject(e)}}});child.once('exit',()=>{clearTimeout(timer);reject(Error('facade exited'))})});
 assert.equal(announced.authentication,'pinned-mutual-tls');const remote={...x.client,port:announced.address.port};
 await ingressControl(remote,{action:'put-user',user:x.user});child.kill('SIGTERM');await once(child,'exit');assert.equal(child.exitCode,0);assert.ok(!stderr.includes(x.user.password));
 assert.equal((await ingressControl(x.client,{action:'status',username:x.user.username})).enabled,true);
});
