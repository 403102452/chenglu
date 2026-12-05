import {legacyClaudeLoginHelp} from '../src/default-help.mjs';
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
function setup(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-help-')),s=new Store(folder),b=new Business(s),admin=s.get("SELECT * FROM users WHERE role='admin'");t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});return {folder,s,b,admin}}
const decoded=envelope=>JSON.parse(Buffer.from(envelope.payload,'base64'));
test('published help excludes drafts and carries signed instance, revision and request identity',t=>{
 const x=setup(t),nonce=randomUUID();x.b.saveContent(x.admin,'faq',{title:'Hidden',body:'private draft',published:false});const envelope=x.b.help({nonce}),value=decoded(envelope);
 assert(verify(null,Buffer.from(envelope.payload,'base64'),x.s.keys.publicKey,Buffer.from(envelope.signature,'base64')));assert(!value.items.some(r=>r.title==='Hidden'));assert.equal(value.instanceId,x.s.keys.instanceId);assert.equal(value.nonce,nonce);assert.equal(value.expiresAt-value.issuedAt,60000);assert(value.items.length>0);
});
test('publish, edit, withdraw and restart preserve monotonically advancing help versions',t=>{
 const x=setup(t),version=x.b.helpRevision(),r=x.b.saveContent(x.admin,'faq',{title:'Guide',body:'First',published:true});assert.equal(x.b.helpRevision(),version+1);
 x.b.saveContent(x.admin,'faq',{id:r.id,title:'Guide',body:'Second',published:true});assert.equal(x.b.helpItems().find(i=>i.id===r.id).version,2);
 x.b.saveContent(x.admin,'faq',{id:r.id,title:'Guide',body:'Second',published:false});assert(!x.b.helpItems().some(i=>i.id===r.id));assert.equal(new Business(x.s).helpRevision(),version+3);
});
test('unauthorized publishing and oversized publication roll back article and revision together',t=>{
 const x=setup(t),version=x.b.helpRevision();assert.throws(()=>x.b.saveContent({role:'user'},'faq',{title:'No',body:'No',published:true}));
 for(let i=0;i<100;i++)x.s.record('faq',randomUUID(),null,{title:'Fixture',body:'Small',version:1,published:true});
 const count=x.s.records('faq').length;assert.throws(()=>x.b.saveContent(x.admin,'faq',{title:'Too many',body:'Small',published:true}));assert.equal(x.s.records('faq').length,count);assert.equal(x.b.helpRevision(),version);
});
test('audit failure restores previous help and its revision',t=>{
 const x=setup(t),before=x.b.helpItems(),version=x.b.helpRevision();x.s.audit=()=>{throw new Error('disk fault')};assert.throws(()=>x.b.saveContent(x.admin,'faq',{title:'New',body:'Cannot commit',published:true}),/disk fault/);assert.deepEqual(x.b.helpItems(),before);assert.equal(x.b.helpRevision(),version);
});
test('actual Swift reader verifies backend published-help envelope',t=>{
 const x=setup(t),nonce=randomUUID(),file=join(x.folder,'help.json'),key=join(x.folder,'key.pem'),now=Date.now();writeFileSync(file,JSON.stringify(x.b.help({nonce})));writeFileSync(key,x.s.keys.publicKey);
 assert.match(execFileSync(resolve('.build/help-probe'),['--verify',file,key,x.s.keys.instanceId,nonce,String(now)],{encoding:'utf8'}),/Verified/);
});
test('public help HTTP works without login, rejects malformed requests and cross-origin reads',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-help-http-')),app=createServer({folder,port:0});await new Promise((yes,no)=>{app.server.once('error',no);app.server.listen(0,'127.0.0.1',yes)});t.after(async()=>{await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
 const base='http://127.0.0.1:'+app.server.address().port;const call=(body,headers={})=>fetch(base+'/api/help',{method:'POST',headers:{'Content-Type':'application/json',...headers},body:JSON.stringify(body)});
 const nonce=randomUUID(),r=await call({nonce});assert.equal(r.status,200);assert.equal(decoded((await r.json()).data).nonce,nonce);assert.equal((await call({nonce:'invalid'})).status,400);assert.equal((await call({nonce},{Origin:'https://unrelated.test'})).status,403);
});

test('native login help updates only the unchanged legacy seed and only once',t=>{
 const x=setup(t),row=x.s.records('faq').find(r=>r.data.title==='怎样从澄路登录 Claude？');
 assert.match(row.data.body,/120秒/);assert.match(row.data.body,/无需重复输入官网密码/);
 x.s.record('faq',row.id,null,{...row.data,body:legacyClaudeLoginHelp,version:1,published:false});x.s.run("DELETE FROM meta WHERE key='help_native_login_v2'");const revision=x.b.helpRevision();
 new Business(x.s);const updated=x.s.recordByID('faq',row.id);assert.equal(updated.data.version,2);assert.equal(updated.data.published,false);assert.match(updated.data.body,/120秒/);assert.equal(x.b.helpRevision(),revision+1);
 new Business(x.s);assert.equal(x.b.helpRevision(),revision+1);
});
test('native login help migration preserves customized operator content',t=>{
 const x=setup(t),row=x.s.records('faq').find(r=>r.data.title==='怎样从澄路登录 Claude？');
 x.s.record('faq',row.id,null,{...row.data,body:'Operator guidance',version:1});x.s.run("DELETE FROM meta WHERE key='help_native_login_v2'");const revision=x.b.helpRevision();
 new Business(x.s);assert.equal(x.s.recordByID('faq',row.id).data.body,'Operator guidance');assert.equal(x.b.helpRevision(),revision);
});
