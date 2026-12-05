import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID,verify} from 'node:crypto';
import {Store,hash} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {ClientActivation} from '../src/client-activation.mjs';

function fixture(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-client-code-')),s=new Store(folder),b=new Business(s),a=new ClientActivation(b);t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});const admin=s.get("SELECT * FROM users WHERE role='admin'"),u=b.createUser({email:'buyer@example.invalid',password:'local-test-password-123'});return {s,b,a,admin,u}}
test('merchant issues one audited acceptance license; ordinary user cannot issue',t=>{
 const {s,a,admin,u}=fixture(t),input={userId:u.id,planId:'personal',requestKey:randomUUID(),confirmTest:true};
 assert.throws(()=>a.issue(u,input));assert.throws(()=>a.issue(admin,{...input,confirmTest:false}));
 const first=a.issue(admin,input),again=a.issue(admin,input);assert.equal(first.code,again.code);assert.equal(first.licenseId,again.licenseId);assert.equal(s.get('SELECT count(*) n FROM licenses').n,1);assert.equal(s.get('SELECT count(*) n FROM orders').n,1);assert.equal(s.get("SELECT count(*) n FROM audit WHERE action='client.acceptance-issue'").n,1);
 assert.throws(()=>a.issue(admin,{...input,planId:'bundle'}));
});
test('code-only activation needs neither web login nor a separate device form; receipt is signed and scoped',t=>{
 const {s,a,admin,u}=fixture(t),issued=a.issue(admin,{userId:u.id,planId:'bundle',requestKey:randomUUID(),confirmTest:true});
 const input={code:issued.code,installation:'mac-'+'a'.repeat(64),requestKey:randomUUID()},first=a.activate(input),retry=a.activate(input);
 assert.equal(first.deviceToken,retry.deviceToken);assert.equal(s.get('SELECT count(*) n FROM devices').n,1);assert.equal(s.get('SELECT count(*) n FROM agreements').n,0);
 assert.equal(verify(null,Buffer.from(first.receipt.payload,'base64'),s.keys.publicKey,Buffer.from(first.receipt.signature,'base64')),true);
 const r=JSON.parse(Buffer.from(first.receipt.payload,'base64'));assert.equal(r.codeHash,hash(input.code));assert.equal(r.tokenHash,hash(first.deviceToken));assert.equal(r.installation,input.installation);assert.equal(r.requestKey,input.requestKey);assert.equal(r.licenseId,issued.licenseId);
 assert.throws(()=>a.activate({...input,installation:'mac-'+'b'.repeat(64)}));assert.throws(()=>a.activate({...input,installation:'mac-'+'b'.repeat(64),requestKey:randomUUID()}));
});
test('invalid, revoked, expired and disabled-account licenses cannot activate or replay',t=>{
 const {s,a,admin,u}=fixture(t),issued=a.issue(admin,{userId:u.id,planId:'bundle',requestKey:randomUUID(),confirmTest:true});
 const input={code:issued.code,installation:'mac-'+'c'.repeat(64),requestKey:randomUUID()};a.activate(input);
 assert.throws(()=>a.activate({...input,code:'TEST-'+'0'.repeat(40),requestKey:randomUUID()}));
 s.run("UPDATE licenses SET state='revoked' WHERE id=?",issued.licenseId);assert.throws(()=>a.activate(input));
 s.run("UPDATE licenses SET state='active',expires=? WHERE id=?",Date.now()-1,issued.licenseId);assert.throws(()=>a.activate(input));
 s.run('UPDATE licenses SET expires=? WHERE id=?',Date.now()+60000,issued.licenseId);s.run('UPDATE users SET disabled=1 WHERE id=?',u.id);assert.throws(()=>a.activate(input));
});
test('activation attempts are bounded and unsigned caller fields do not grant access',t=>{
 const {a}=fixture(t);for(let n=0;n<20;n++)assert.throws(()=>a.activate({code:'bad',codeOnly:true,active:true}));assert.throws(()=>a.activate({}),e=>e.status===429);
});


test('HTTP activation rejects browser cross-origin requests and requires admin for issuance',async t=>{
 const {createServer}=await import('../src/server.mjs');
 const folder=mkdtempSync(join(tmpdir(),'chenglu-client-http-')),app=createServer({folder,port:0});
 await new Promise(resolve=>app.server.listen(0,'127.0.0.1',resolve));
 t.after(async()=>{await new Promise(resolve=>app.server.close(resolve));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const base='http://127.0.0.1:'+app.server.address().port;
 const post=async(path,body,headers={})=>{const r=await fetch(base+path,{method:'POST',headers:{'Content-Type':'application/json',...headers},body:JSON.stringify(body)});return {status:r.status,body:await r.json()}};
 assert.equal((await post('/api/admin/client-licenses',{})).status,401);
 const admin=app.store.get("SELECT * FROM users WHERE role='admin'"),user=app.business.createUser({email:'http-buyer@example.invalid',password:'local-test-password-123'});
 const issued=new ClientActivation(app.business).issue(admin,{userId:user.id,planId:'personal',requestKey:randomUUID(),confirmTest:true});
 const body={code:issued.code,installation:'mac-'+'e'.repeat(64),requestKey:randomUUID()};
 assert.equal((await post('/api/client/activate',body,{Origin:base})).status,403);
 assert.equal((await post('/api/client/activate',{...body,padding:'x'.repeat(4100)})).status,413);
 const result=await post('/api/client/activate',body);assert.equal(result.status,200);assert.ok(result.body.data.receipt);
 const prep=await post('/api/device/preparation',{nonce:randomUUID()},{Authorization:'Bearer '+result.body.data.deviceToken});assert.equal(prep.status,200);
});
