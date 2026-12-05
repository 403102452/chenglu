import test from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID,verify} from 'node:crypto';
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {execFileSync} from 'node:child_process';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {createServer} from '../src/server.mjs';
function setup(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-usage-')),s=new Store(folder);let now=Date.parse('2026-11-30T12:00:00Z');const b=new Business(s,{clock:()=>now});
 const u=b.createUser({email:'usage@example.test',password:'Usage-fixture-password-42'});b.accept(u,{version:b.agreement,accepted:true});const l=b.trial(u),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'usage',name:'Fixture',platform:'macos'});
 t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});return {folder,s,b,u,l,d,advance:ms=>{now+=ms},input:{sessionId:randomUUID(),day:'2026-11-30',licenseId:l.id,upload:100,download:200}};
}
test('dated report is idempotent across lost acknowledgement, restart and UTC month change',t=>{
 const x=setup(t);x.advance(2*86400000);const a=x.b.reportUsage(x.d.deviceToken,x.input);x.b.reportUsage(x.d.deviceToken,x.input);
 assert.equal(a.period,'2026-11');assert.equal(x.b.usage(x.u).download,0);assert.equal(x.b.usageForLicense(x.l.id,'2026-11').download,200);
 const store=new Store(x.folder);try{const restarted=new Business(store,{clock:x.b.now});restarted.reportUsage(x.d.deviceToken,x.input);assert.equal(restarted.usageForLicense(x.l.id,'2026-11').download,200)}finally{store.close()}
 x.b.reportUsage(x.d.deviceToken,{...x.input,day:'2026-12-01',upload:5,download:10});assert.equal(x.b.usage(x.u).download,10);assert.equal(x.b.usage(x.u).days.length,2);
});
test('out-of-order, invalid date, future day, negative and fractional reports cannot mutate totals',t=>{
 const x=setup(t);x.b.reportUsage(x.d.deviceToken,x.input);
 for(const patch of [{download:199},{day:'2026-02-30'},{day:'2026-12-01'},{day:'2026-11-29'},{upload:-1},{upload:1.2}])assert.throws(()=>x.b.reportUsage(x.d.deviceToken,{...x.input,...patch}));
 assert.equal(x.b.usage(x.u).download,200);assert.equal(x.s.records('usage-cursor').length,1);
});
test('delayed original-license traffic never charges replacement license',t=>{
 const x=setup(t),newId=x.b.issueLicense(x.u.id,x.b.plans().find(p=>p.id==='personal'));x.s.run('UPDATE devices SET license_id=? WHERE id=?',newId,x.d.deviceId);
 x.b.reportUsage(x.d.deviceToken,x.input);assert.equal(x.b.usageForLicense(x.l.id).download,200);assert.equal(x.b.usageForLicense(newId).download,0);
 x.b.reportUsage(x.d.deviceToken,{...x.input,licenseId:newId,upload:7,download:11});assert.equal(x.b.usageForLicense(newId).download,11);
});
test('expired license accepts historical usage while configuration remains denied',t=>{
 const x=setup(t);x.advance(9*86400000);assert.throws(()=>x.b.config(x.d.deviceToken));x.b.reportUsage(x.d.deviceToken,x.input);assert.equal(x.b.usageForLicense(x.l.id,'2026-11').download,200);
 assert.throws(()=>x.b.reportUsage(x.d.deviceToken,{...x.input,day:'2026-12-09'}));
});
test('cross-account license and revoked device cannot report or see another daily ledger',t=>{
 const x=setup(t),other=x.b.createUser({email:'other@example.test',password:'Other-fixture-password-42'});x.b.accept(other,{version:x.b.agreement,accepted:true});const l=x.b.trial(other);
 assert.throws(()=>x.b.reportUsage(x.d.deviceToken,{...x.input,licenseId:l.id}));x.b.reportUsage(x.d.deviceToken,x.input);assert.deepEqual(x.b.usage(other).days,[]);
 x.b.unbind(x.u,x.d.deviceId);assert.throws(()=>x.b.reportUsage(x.d.deviceToken,{...x.input,download:300}));assert.equal(x.b.usageForLicense(x.l.id).download,200);
});
test('failure at daily write rolls back cumulative cursor and monthly write together',t=>{
 const x=setup(t),record=x.s.record.bind(x.s);x.s.record=(kind,...args)=>{if(kind==='usage-day')throw new Error('disk fault');return record(kind,...args)};
 assert.throws(()=>x.b.reportUsage(x.d.deviceToken,x.input),/disk fault/);assert.equal(x.s.records('usage-cursor').length,0);assert.equal(x.b.usage(x.u).download,0);
 x.s.record=record;x.b.reportUsage(x.d.deviceToken,x.input);assert.equal(x.b.usage(x.u).download,200);
});
test('receipt signing failure cannot commit unacknowledgeable accounting',t=>{
 const x=setup(t);x.s.signed=()=>{throw new Error('sign fault')};assert.throws(()=>x.b.reportUsage(x.d.deviceToken,x.input),/sign fault/);assert.equal(x.s.records('usage-day').length,0);assert.equal(x.s.records('usage-cursor').length,0);
});
test('unsafe accumulated month is rejected atomically and historical quota does not consume current month',t=>{
 const x=setup(t);x.s.record('usage',x.l.id+':usage:2026-11',x.u.id,{upload:0,download:Number.MAX_SAFE_INTEGER});assert.throws(()=>x.b.reportUsage(x.d.deviceToken,x.input));assert.equal(x.s.records('usage-cursor').length,0);
 x.s.record('usage',x.l.id+':usage:2026-11',x.u.id,{upload:0,download:0});x.s.record('license-terms',x.l.id+':terms',x.u.id,{trafficLimitBytes:100});x.advance(2*86400000);x.b.reportUsage(x.d.deviceToken,x.input);assert(x.b.config(x.d.deviceToken).signature);
 x.b.reportUsage(x.d.deviceToken,{...x.input,day:'2026-12-01'});assert.throws(()=>x.b.config(x.d.deviceToken),/额度/);
});
test('actual Swift reader verifies backend dated and legacy receipts',t=>{
 const x=setup(t),key=join(x.folder,'public.pem'),receipt=join(x.folder,'receipt.json'),entry=join(x.folder,'entry.json');writeFileSync(key,x.s.keys.publicKey);
 for(const legacy of [false,true]){
   const input=legacy?{sessionId:randomUUID(),upload:3,download:4}:x.input,r=x.b.reportUsage(x.d.deviceToken,input).receipt;
   assert(verify(null,Buffer.from(r.payload,'base64'),x.s.keys.publicKey,Buffer.from(r.signature,'base64')));
   writeFileSync(receipt,JSON.stringify(r));writeFileSync(entry,JSON.stringify({id:randomUUID(),owner:501,session:input.sessionId,...(!legacy?{day:input.day,licenseID:x.l.id}:{}),binding:{deviceID:x.d.deviceId,deviceToken:x.d.deviceToken,publicKeyPEM:x.s.keys.publicKey,exitID:'fixture',revision:1},upload:input.upload,download:input.download,acknowledgedUpload:0,acknowledgedDownload:0}));
   assert.match(execFileSync(resolve('.build/traffic-probe'),['--verify',receipt,entry,key],{encoding:'utf8'}),/Verified/);
 }
});
test('actual loopback HTTP retries preserve one dated charge and require device authorization',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-usage-http-')),app=createServer({folder,port:0});await new Promise((yes,no)=>{app.server.once('error',no);app.server.listen(0,'127.0.0.1',yes)});t.after(async()=>{await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const b=app.business,u=b.createUser({email:'http@example.test',password:'Usage-http-password-42'});b.accept(u,{version:b.agreement,accepted:true});const l=b.trial(u),d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:'http',name:'Fixture',platform:'macos'}),input={sessionId:randomUUID(),licenseId:l.id,day:new Date().toISOString().slice(0,10),upload:7,download:9};
 const call=token=>fetch('http://127.0.0.1:'+app.server.address().port+'/api/device/usage',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token},body:JSON.stringify(input)});
 assert.equal((await call('invalid')).status,401);for(let i=0;i<2;i++){const r=await call(d.deviceToken);assert.equal(r.status,200);assert((await r.json()).data.receipt.signature)}assert.equal(b.usage(u).download,9);
});
