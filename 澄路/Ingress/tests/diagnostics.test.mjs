import test from 'node:test';
import assert from 'node:assert/strict';
import https from 'node:https';
import net from 'node:net';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {certificates} from './helpers/certificates.mjs';
import {createTargetDiagnostics} from '../src/diagnostics.mjs';
import {createIngress,publicIPv4} from '../src/server.mjs';
import {IngressStore} from '../src/store.mjs';
import {listenControl,control} from '../src/control.mjs';
import {networkDiagnostics} from '../../Business/src/network-diagnostics.mjs';

async function fixture(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-diagnostic-')),keys=certificates(folder),requests=[],beforeClose=[];
 let code=204,hold=false;
 const server=https.createServer({key:readFileSync(keys.file('server.key')),cert:readFileSync(keys.file('server.pem'))},(req,res)=>{
  requests.push({method:req.method,url:req.url,headers:req.headers,local:req.socket.remoteAddress});
  if(!hold){res.writeHead(code,{Location:'https://must-not-follow.invalid/secret', 'Set-Cookie':'private=must-not-retain'});res.end('PRIVATE_RESPONSE_BODY')}
 });await new Promise(r=>server.listen(0,'127.0.0.1',r));
 t.after(async()=>{for(const close of beforeClose)await close();server.closeAllConnections();await new Promise(r=>server.close(r));rmSync(folder,{recursive:true,force:true})});
 const options={enabled:true,egressIPv4:'127.0.0.1',publicIPv4,fixture:{ca:readFileSync(keys.file('ca.pem')),port:server.address().port,timeoutMs:300}};
 return {folder,server,requests,options,beforeClose,set(c,h=false){code=c;hold=h}};
}
test('actual HTTPS HEAD distinguishes rejection from transport failure and never follows redirects or retains secrets',async t=>{
 const x=await fixture(t),d=createTargetDiagnostics(x.options);t.after(()=>d.close());
 for(const [code,state] of [[204,'http-response'],[302,'http-response'],[401,'http-denied'],[403,'http-denied'],[429,'http-denied'],[503,'http-error']]){
  x.set(code);await d.run();assert.equal(d.snapshot().state,state);assert.equal(d.snapshot().httpStatus,code);
 }
 assert.equal(x.requests.length,6);for(const r of x.requests){assert.equal(r.method,'HEAD');assert.equal(r.url,'/login');assert.equal(r.local,'127.0.0.1');assert.equal(r.headers.authorization,undefined);assert.equal(r.headers.cookie,undefined)}
 const v=JSON.stringify(d.snapshot());for(const secret of ['PRIVATE','must-not','Location','Cookie'])assert.ok(!v.includes(secret));
});
test('bounded single-flight timeout and shutdown cannot publish late results',async t=>{
 const x=await fixture(t),d=createTargetDiagnostics(x.options);x.set(200,true);
 const a=d.run(),b=d.run();assert.equal(a,b);await a;assert.equal(d.snapshot().state,'timeout');assert.equal(x.requests.length,1);
 const previous=d.snapshot();const pending=d.run();await d.close();await pending;assert.deepEqual(d.snapshot(),previous);await d.run();assert.equal(x.requests.length<=2,true);
});
test('disabled probing and nonpublic DNS never contact a target; DNS failure has its own state',async()=>{
 let calls=0;const lookup=async()=>{calls++;return [{address:'127.0.0.1'}]};
 const disabled=createTargetDiagnostics({egressIPv4:'127.0.0.1',publicIPv4,lookup});await disabled.run();assert.equal(calls,0);assert.equal(disabled.snapshot().state,'unknown');await disabled.close();
 const blocked=createTargetDiagnostics({enabled:true,egressIPv4:'127.0.0.1',publicIPv4,lookup});await blocked.run();assert.equal(blocked.snapshot().state,'dns-failed');await blocked.close();
 const failed=createTargetDiagnostics({enabled:true,egressIPv4:'127.0.0.1',publicIPv4,lookup:async()=>{throw Error('PRIVATE_DNS_DETAIL')}});await failed.run();assert.deepEqual(Object.keys(failed.snapshot()).sort(),['measuredAt','state']);assert.equal(failed.snapshot().state,'dns-failed');await failed.close();
});
test('TCP refusal and certificate rejection remain distinct',async t=>{
 const x=await fixture(t),badTLS=createTargetDiagnostics({...x.options,fixture:{...x.options.fixture,ca:'not a trusted certificate'}});await badTLS.run();assert.equal(badTLS.snapshot().state,'tls-failed');await badTLS.close();
 const reserved=net.createServer();await new Promise(r=>reserved.listen(0,'127.0.0.1',r));const port=reserved.address().port;await new Promise(r=>reserved.close(r));
 const refused=createTargetDiagnostics({...x.options,fixture:{...x.options.fixture,port}});await refused.run();assert.equal(refused.snapshot().state,'connect-failed');await refused.close();
});
test('real private control receipt includes separately timed probe; status does not run extra probes',async t=>{
 const x=await fixture(t),store=new IngressStore(join(x.folder,'store'));
 store.setUser({username:'fixture',binding:'cl_'+'a'.repeat(64),password:'synthetic-credential-not-in-diagnostics',enabled:true,expires:Date.now()+90000,expectedRevision:0,policy:{monthlyBytes:100000,rateMbps:10,connections:2,overage:'suspend',existingConnections:'disconnect'}});
 x.set(403);const ingress=createIngress({store,egressIPv4:'127.0.0.1',diagnostics:true,diagnosticFixture:x.options.fixture});await ingress.listen();const local=await listenControl(ingress);
 x.beforeClose.push(async()=>{await local.close();await ingress.close();store.close()});
 let receipt;for(let i=0;i<50;i++){receipt=await control(store.folder,{action:'status',username:'fixture'});if(receipt.diagnostics.exitTarget.state!=='unknown')break;await new Promise(r=>setTimeout(r,10))}
 const projected=networkDiagnostics(receipt.diagnostics,Date.now());assert.equal(projected.exitTarget.state,'http-denied');assert.equal(projected.exitTarget.httpStatus,403);assert.equal(projected.entryExit.state,'same-host');assert.equal(projected.clientEntry.state,'unknown');
 for(let i=0;i<4;i++)await control(store.folder,{action:'status',username:'fixture'});assert.equal(x.requests.length,1);assert.equal(store.usage('fixture').uploadBytes,0);assert.equal(store.usage('fixture').downloadBytes,0);
});
