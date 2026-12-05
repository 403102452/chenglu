import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID,webcrypto} from 'node:crypto';
import vm from 'node:vm';
import {Store,hash} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {AttachmentUploads} from '../src/attachment-uploads.mjs';
import {createServer} from '../src/server.mjs';
const data=Buffer.from('diagnostic plain report\n'.repeat(9000));
const metadata=(bytes=data)=>({name:'report.txt',mime:'text/plain',size:bytes.length,sha256:hash(bytes),requestKey:randomUUID()});
function setup(t){const home=mkdtempSync(join(tmpdir(),'chenglu-chunks-'));let s=new Store(home),b=new Business(s),u=b.createUser({email:'owner@example.test',password:'chunk-fixture-password'}),v=b.createUser({email:'other@example.test',password:'chunk-fixture-password'}),a=new AttachmentUploads(b);const x={home,s,b,u,v,a,reopen(){s.close();s=new Store(home);b=new Business(s);a=new AttachmentUploads(b);Object.assign(x,{s,b,a});}};t.after(()=>{s.close();rmSync(home,{recursive:true,force:true})});return x}
function part(uploadId,index,bytes=data){const p=bytes.subarray(index*65536,(index+1)*65536);return {uploadId,index,base64:p.toString('base64'),sha256:hash(p)}}
function fill(x,uploadId,bytes=data){for(let i=0;i<Math.ceil(bytes.length/65536);i++)x.a.chunk(x.u,part(uploadId,i,bytes))}
test('parts persist encrypted across restart and finish exactly once with a stable receipt',t=>{
 const x=setup(t),meta=metadata(),id=x.a.begin(x.u,meta).uploadId;x.a.chunk(x.u,part(id,0));assert(!JSON.stringify(x.s.records('attachment-part')).includes('diagnostic plain'));
 x.reopen();assert.equal(x.a.begin(x.u,meta).uploadId,id);assert.equal(x.a.status(x.u,{uploadId:id}).received.length,1);
 fill(x,id);assert.equal(x.s.records('attachment-part').length,Math.ceil(data.length/65536));const a=x.a.finish(x.u,{uploadId:id});assert.equal(x.a.finish(x.u,{uploadId:id}).id,a.id);assert.equal(x.s.records('attachment').length,1);assert.equal(x.s.records('attachment-part').length,0);assert.equal(Buffer.from(x.b.getAttachment(x.u,a.id).base64,'base64').compare(data),0);
});
test('owner isolation covers status, chunk, finish and cancel including administrator sessions',t=>{
 const x=setup(t),id=x.a.begin(x.u,metadata()).uploadId,admin=x.s.get("SELECT * FROM users WHERE role='admin'");
 for(const user of [x.v,admin])for(const action of ['status','chunk','finish','cancel'])assert.throws(()=>x.a[action](user,action==='chunk'?part(id,0):{uploadId:id}),e=>e.status===403);
 assert.equal(x.s.records('attachment-part').length,0);
});
test('invalid metadata, wrong sizes, forged digests and altered duplicate parts cannot modify uploads',t=>{
 const x=setup(t);for(const patch of [{size:512001},{size:0},{sha256:'bad'},{name:'../report.txt'},{mime:'__proto__'}])assert.throws(()=>x.a.begin(x.u,{...metadata(),...patch}));
 const id=x.a.begin(x.u,metadata()).uploadId,p=part(id,0);for(const patch of [{index:-1},{index:0.5},{index:99},{base64:'AAAA'},{sha256:'0'.repeat(64)},{base64:p.base64+'\n'}])assert.throws(()=>x.a.chunk(x.u,{...p,...patch}));
 x.a.chunk(x.u,p);assert.equal(x.a.chunk(x.u,p).duplicate,true);const changed=Buffer.alloc(65536,65);assert.throws(()=>x.a.chunk(x.u,{...p,base64:changed.toString('base64'),sha256:hash(changed)}),e=>e.status===409);assert.equal(x.a.status(x.u,{uploadId:id}).received.length,1);
});
test('finish requires every part, full-file hash and real file validation; JSON remains redacted',t=>{
 const x=setup(t),id=x.a.begin(x.u,{...metadata(),sha256:'0'.repeat(64)}).uploadId;assert.throws(()=>x.a.finish(x.u,{uploadId:id}),/尚未传完/);fill(x,id);assert.throws(()=>x.a.finish(x.u,{uploadId:id}),/完整文件摘要/);
 const fake=Buffer.from('89504e470d0a1a0a','hex'),p={...metadata(fake),name:'fake.png',mime:'image/png'},fid=x.a.begin(x.u,p).uploadId;fill(x,fid,fake);assert.throws(()=>x.a.finish(x.u,{uploadId:fid}),/图片/);assert.equal(x.s.records('attachment').length,0);
 const json=Buffer.from(JSON.stringify({token:'raw-private-token',note:'keep note'})),jid=x.a.begin(x.u,{...metadata(json),name:'check.json',mime:'application/json'}).uploadId;fill(x,jid,json);const result=x.a.finish(x.u,{uploadId:jid}),saved=Buffer.from(x.b.getAttachment(x.u,result.id).base64,'base64').toString();assert(result.redacted);assert(!saved.includes('raw-private-token'));assert.equal(JSON.parse(saved).note,'keep note');
});
test('cancel clears parts, is idempotent and refuses resurrection or deletion of submitted evidence',t=>{
 const x=setup(t),meta=metadata(),id=x.a.begin(x.u,meta).uploadId;x.a.chunk(x.u,part(id,0));x.a.cancel(x.u,{uploadId:id});assert.equal(x.s.records('attachment-part').length,0);assert.equal(x.a.cancel(x.u,{uploadId:id}).duplicate,true);assert.throws(()=>x.a.begin(x.u,meta),e=>e.status===410);assert.throws(()=>x.a.chunk(x.u,part(id,0)),e=>e.status===409);
 const next=x.a.begin(x.u,metadata()).uploadId;fill(x,next);const result=x.a.finish(x.u,{uploadId:next});x.b.createTicket(x.u,{category:'建议或其他',title:'saved evidence',body:'keep this',attachments:[result.id]});assert.throws(()=>x.a.cancel(x.u,{uploadId:next}),e=>e.status===409);assert.equal(x.a.status(x.u,{uploadId:next}).state,'complete');assert(x.b.getAttachment(x.u,result.id));
});
test('completed but unused uploads can be discarded and begin replay cannot return a dead object',t=>{
 const x=setup(t),meta=metadata(),id=x.a.begin(x.u,meta).uploadId;fill(x,id);const result=x.a.finish(x.u,{uploadId:id});x.b.discardAttachment(x.u,result.id);assert.throws(()=>x.a.begin(x.u,meta),e=>e.status===410);x.a.cancel(x.u,{uploadId:id});assert.equal(x.a.status(x.u,{uploadId:id}).state,'cancelled');
});
test('expire and per-owner quota bound partial storage without touching other owners',t=>{
 const x=setup(t),ids=Array.from({length:20},()=>x.a.begin(x.u,metadata()).uploadId);assert.throws(()=>x.a.begin(x.u,metadata()),e=>e.status===409);const other=x.a.begin(x.v,metadata()).uploadId;x.a.chunk(x.u,part(ids[0],0));
 const old=x.s.recordByID('attachment-upload',ids[0]);x.s.record('attachment-upload',old.id,x.u.id,{...old.data,expiresAt:Date.now()-1});x.a.cleanup(x.u);assert.equal(x.a.status(x.u,{uploadId:old.id}).state,'expired');assert.equal(x.s.records('attachment-part').length,0);assert.equal(x.a.status(x.v,{uploadId:other}).state,'uploading');assert(x.a.begin(x.u,metadata()).uploadId);
});
test('failed finish commit rolls back attachment, receipt and part removal for a safe retry',t=>{
 const x=setup(t),id=x.a.begin(x.u,metadata()).uploadId;fill(x,id);const audit=x.s.audit.bind(x.s);x.s.audit=(actor,action,...rest)=>{if(action==='attachment.finish')throw Error('disk fault');return audit(actor,action,...rest)};
 assert.throws(()=>x.a.finish(x.u,{uploadId:id}),/disk fault/);assert.equal(x.s.records('attachment').length,0);assert.equal(x.a.status(x.u,{uploadId:id}).state,'uploading');assert(x.s.records('attachment-part').length>0);x.s.audit=audit;assert(x.a.finish(x.u,{uploadId:id}).id);
});
const context=vm.createContext({module:{exports:{}},crypto:webcrypto,Uint8Array,Error,btoa:v=>Buffer.from(v,'binary').toString('base64')});vm.runInContext(readFileSync(new URL('../public/attachment-upload.js',import.meta.url),'utf8'),context);const {createAttachmentUploader}=context.module.exports;
const browserFile=(bytes=data)=>({name:'report.txt',type:'text/plain',size:bytes.length,arrayBuffer:async()=>bytes.buffer.slice(bytes.byteOffset,bytes.byteOffset+bytes.length)});
test('browser resumes a lost chunk acknowledgement without sending confirmed bytes again',async t=>{
 const x=setup(t),key=randomUUID(),sent=[];let lose=true;const request=async(path,input)=>{const action=path.split('/').at(-1),result=x.a[action](x.u,input);if(action==='chunk'){sent.push(input.index);if(input.index===1&&lose){lose=false;throw Error('lost acknowledgement')}}return result};
 const upload=createAttachmentUploader({request});await assert.rejects(upload(browserFile(),key),/lost acknowledgement/);const result=await upload(browserFile(),key);assert.deepEqual(sent,[0,1,2,3]);assert.equal(x.s.records('attachment').length,1);assert.equal((await upload(browserFile(),key))[0],result[0]);assert.deepEqual(sent,[0,1,2,3]);
});
test('browser pause keeps partial state and cancellation cleans it before a new upload',async t=>{
 const x=setup(t),controller=new AbortController();let uploadId;const upload=createAttachmentUploader({request:async(path,input)=>x.a[path.split('/').at(-1)](x.u,input)});
 await assert.rejects(upload(browserFile(),randomUUID(),{signal:controller.signal,onState:p=>{uploadId=p.uploadId;if(p.bytes>0)controller.abort()}}),/暂停/);assert.equal(x.a.status(x.u,{uploadId}).received.length,1);await upload.cancel(uploadId);assert.equal(x.s.records('attachment-part').length,0);
});
test('real HTTP chunk endpoints enforce sessions and origin and complete a browser upload',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-chunk-http-')),app=createServer({folder,port:0});t.after(async()=>{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});await new Promise(r=>app.server.listen(0,'127.0.0.1',r));
 const base='http://127.0.0.1:'+app.server.address().port,password='chunk-http-fixture-password',u=app.business.createUser({email:'chunk-http@example.test',password}),token=app.business.login({email:u.email,password}).token;
 const call=async(path,body,headers={Authorization:'Bearer '+token})=>{const r=await fetch(base+'/api'+path,{method:'POST',headers:{'Content-Type':'application/json',...headers},body:JSON.stringify(body)});return {status:r.status,body:await r.json()}};
 assert.equal((await call('/attachments/begin',metadata(),{})).status,401);assert.equal((await call('/attachments/begin',metadata(),{Authorization:'Bearer '+token,Origin:'https://foreign.example'})).status,403);
 const upload=createAttachmentUploader({request:async(path,body)=>{const r=await call(path,body);assert.equal(r.status,200);return r.body.data}}),ids=await upload(browserFile(),randomUUID());const ticket=await call('/tickets',{category:'建议或其他',title:'chunk HTTP',body:'completed',attachments:ids});assert.equal(ticket.status,200);assert.equal(app.store.records('attachment-part').length,0);assert.equal((await fetch(base+'/attachment-upload.js')).status,200);
});

vm.runInContext(readFileSync(new URL('../public/ticket-drafts.js',import.meta.url),'utf8'),context);const {createTicketDrafts}=context.module.exports;
const memoryStorage=()=>{const m=new Map();return {getItem:k=>m.get(k),setItem:(k,v)=>m.set(k,v),removeItem:k=>m.delete(k)}};
test('draft remembers upload identity across a pause and removes encrypted partials without losing text',async t=>{
 const x=setup(t),storage=memoryStorage(),make=()=>createTicketDrafts({storage,uuid:randomUUID}).open(x.u.id,'new'),controller=new AbortController();let draft=make();draft.capture({body:'keep draft text'});draft.selectFiles([browserFile()]);
 const client=createAttachmentUploader({request:async(path,input)=>x.a[path.split('/').at(-1)](x.u,input)});
 const upload=(file,key,onState)=>client(file,key,{signal:controller.signal,onState:p=>{onState(p);if(p.bytes>0)controller.abort()}});upload.cancel=client.cancel;
 await assert.rejects(draft.attachments(upload,async()=> 'stable-file'),/暂停/);draft=make();assert(draft.attachmentEntries[0].uploadId);assert.equal(x.s.records('attachment-part').length,1);
 await draft.removeAttachmentAt(draft.attachmentEntries[0].localId,()=>assert.fail(),client.cancel);assert.equal(x.s.records('attachment-part').length,0);assert.equal(draft.attachmentEntries.length,0);assert.equal(draft.values.body,'keep draft text');
});
test('discarding a whole draft cancels each unfinished upload before forgetting metadata',async t=>{
 const x=setup(t),storage=memoryStorage(),draft=createTicketDrafts({storage,uuid:randomUUID}).open(x.u.id,'new');draft.selectFiles([browserFile(),{...browserFile(),name:'second.txt'}]);
 const ids=[];await assert.rejects(draft.attachments(async(file,key,onState)=>{const input={...metadata(),name:file.name,requestKey:key},uploadId=x.a.begin(x.u,input).uploadId;ids.push(uploadId);onState({uploadId,bytes:0,total:file.size});x.a.chunk(x.u,part(uploadId,0));throw Error('connection lost')},async f=>f.name),/connection lost/);
 await draft.discardAll(()=>assert.fail(),async uploadId=>x.a.cancel(x.u,{uploadId}));assert.equal(x.s.records('attachment-part').length,0);assert.equal(x.a.status(x.u,{uploadId:ids[0]}).state,'cancelled');assert.equal(createTicketDrafts({storage,uuid:randomUUID}).open(x.u.id,'new').attachmentEntries.length,0);
});
