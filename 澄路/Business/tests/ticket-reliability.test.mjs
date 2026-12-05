import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import vm from 'node:vm';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';

function setup(t){const dir=mkdtempSync(join(tmpdir(),'chenglu-ticket-')),s=new Store(dir),b=new Business(s);t.after(()=>{s.close();rmSync(dir,{recursive:true,force:true})});const u=b.createUser({email:'ticket@example.test',password:'ticket-fixture-password'}),v=b.createUser({email:'other@example.test',password:'ticket-fixture-password'}),admin=s.get("SELECT * FROM users WHERE role='admin'");return {s,b,u,v,admin}}
const input=()=>({category:'建议或其他',title:'测试工单',body:'测试描述',requestKey:randomUUID()});
test('lost create response retries return same ticket and one audit, but reject altered payload',t=>{
 const {s,b,u}=setup(t),p=input(),a=b.createTicket(u,p),again=b.createTicket(u,p);assert.equal(a.id,again.id);assert.equal(again.duplicate,true);assert.equal(s.records('ticket').length,1);assert.equal(s.all("SELECT * FROM audit WHERE action='ticket.create'").length,1);assert.throws(()=>b.createTicket(u,{...p,body:'changed'}),/内容与上次不同/);
});
test('request keys are scoped to owners and reply targets',t=>{
 const {s,b,u,v}=setup(t),p=input(),a=b.createTicket(u,p),other=b.createTicket(v,p);assert.notEqual(a.id,other.id);assert.throws(()=>b.replyTicket(v,a.id,{body:'bad',requestKey:p.requestKey}),/无权/);const second=b.createTicket(u,input());b.replyTicket(u,a.id,{body:'one',requestKey:p.requestKey});b.replyTicket(u,second.id,{body:'two',requestKey:p.requestKey});assert.equal(s.records('ticket').length,3);
});
test('reply replay after closure is a receipt, not another message or notification',t=>{
 const {s,b,u,admin}=setup(t),a=b.createTicket(u,input()),p={body:'客服回复',requestKey:randomUUID()};const reply=b.replyTicket(admin,a.id,p);b.ticketState(u,a.id,{state:'closed',rating:5});assert.equal(b.replyTicket(admin,a.id,p).messageId,reply.messageId);assert.equal(b.ticket(u,a.id).messages.length,2);assert.equal(b.messages(u).filter(x=>x.kind==='ticket_reply').length,1);assert.equal(s.all("SELECT * FROM audit WHERE action='ticket.reply'").length,1);assert.throws(()=>b.replyTicket(admin,a.id,{...p,requestKey:randomUUID()}),/已关闭/);
});
test('failed reply transaction rolls back message, notification and idempotency record',t=>{
 const {s,b,u,admin}=setup(t),a=b.createTicket(u,input()),p={body:'retry',requestKey:randomUUID()},audit=s.audit.bind(s);s.audit=(actor,action,...rest)=>{if(action==='ticket.reply')throw Error('disk failure');return audit(actor,action,...rest)};assert.throws(()=>b.replyTicket(admin,a.id,p),/disk failure/);assert.equal(b.ticket(u,a.id).messages.length,1);assert.equal(b.messages(u).length,0);s.audit=audit;b.replyTicket(admin,a.id,p);assert.equal(b.ticket(u,a.id).messages.length,2);
});
test('attachment upload retries preserve one encrypted object and validate owner and content',t=>{
 const {s,b,u,v}=setup(t),p={name:'report.txt',mime:'text/plain',base64:Buffer.from('redacted report').toString('base64'),requestKey:randomUUID()},a=b.attachment(u,p);assert.equal(b.attachment(u,p).id,a.id);assert.equal(s.records('attachment').length,1);assert.throws(()=>b.attachment(u,{...p,base64:Buffer.from('changed').toString('base64')}),/内容与上次不同/);assert.throws(()=>b.createTicket(v,{...input(),attachments:[a.id]}),/无权/);assert.throws(()=>b.createTicket(u,{...input(),attachments:[a.id,a.id]}),/重复/);assert(!JSON.stringify(s.records('ticket-submit')).includes(p.base64));
});
test('rating is once per ticket, owner only and retained after reopen',t=>{
 const {b,u,admin}=setup(t),a=b.createTicket(u,input());assert.throws(()=>b.ticketState(admin,a.id,{state:'closed',rating:5}),/只有/);assert.throws(()=>b.ticketState(u,a.id,{state:'open',rating:5}),/关闭/);b.ticketState(u,a.id,{state:'closed',rating:4});assert.equal(b.ticketState(u,a.id,{state:'closed',rating:4}).duplicate,true);b.ticketState(u,a.id,{state:'open'});b.replyTicket(admin,a.id,{body:'follow up'});assert.throws(()=>b.ticketState(u,a.id,{state:'closed',rating:5}),/已评价/);b.ticketState(u,a.id,{state:'closed'});assert.equal(b.ticket(u,a.id).rating,4);
});
test('separate processes append without losing replies and coalesce the same request',async t=>{
 const {s,b,u}=setup(t),a=b.createTicket(u,input()),execute=promisify(execFile);
 const program=`import {Store} from ${JSON.stringify(new URL('../src/store.mjs',import.meta.url).href)};import {Business} from ${JSON.stringify(new URL('../src/service.mjs',import.meta.url).href)};const [folder,uid,tid,body,requestKey]=process.argv.slice(1);const s=new Store(folder),b=new Business(s);b.replyTicket(s.get('SELECT * FROM users WHERE id=?',uid),tid,{body,requestKey});s.close();`;
 const call=(body,key)=>execute(process.execPath,['--input-type=module','-e',program,s.folder,u.id,a.id,body,key]);
 await Promise.all([call('parallel one',randomUUID()),call('parallel two',randomUUID())]);assert.equal(b.ticket(u,a.id).messages.length,3);
 const key=randomUUID();await Promise.all([call('duplicate request',key),call('duplicate request',key)]);assert.equal(b.ticket(u,a.id).messages.length,4);
});

const context=vm.createContext({module:{exports:{}},AbortController,setTimeout,clearTimeout});vm.runInContext(readFileSync(new URL('../public/ticket-drafts.js',import.meta.url),'utf8'),context);const {createTicketDrafts,createTicketTransport}=context.module.exports;
test('removing a draft attachment preserves text but rotates the upload key before reattaching',async()=>{
 const m=createTicketDrafts({storage:storage(),uuid:randomUUID}),d=m.open(randomUUID(),'new'),keys=[],file={name:'report.txt',size:2};d.capture({body:'keep me'});await d.attachment(file,async(f,key)=>{keys.push(key);return [randomUUID()]},async()=> 'same');assert(d.attachmentID);d.removeAttachment();assert.equal(d.attachmentID,null);assert.equal(d.values.body,'keep me');assert.equal((await d.attachment(null,()=>assert.fail(),()=>assert.fail())).length,0);await d.attachment(file,async(f,key)=>{keys.push(key);return [randomUUID()]},async()=> 'same');assert.notEqual(keys[0],keys[1]);
});
function storage(){const data=new Map();return {getItem:k=>data.get(k)||null,setItem:(k,v)=>data.set(k,v),removeItem:k=>data.delete(k),key:i=>[...data.keys()][i],get length(){return data.size}}}
test('draft survives reopen with same key and is isolated by account and target',()=>{
 const s=storage(),uid=randomUUID(),owner2=randomUUID(),make=()=>createTicketDrafts({storage:s,uuid:randomUUID}),a=make().open(uid,'new');a.capture({title:'title',body:'body',sessionKey:'must not persist'});const b=make().open(uid,'new');assert.equal(b.values.body,'body');assert.equal(b.requestKey,a.requestKey);assert.equal(make().open(owner2,'new').values.body,undefined);assert.equal(make().open(uid,'reply:'+randomUUID()).values.body,undefined);assert(!s.getItem(s.key(0)).includes('must not persist'));b.clear();assert.equal(make().open(uid,'new').values.body,undefined);
});
test('lost upload response retries same key; successful upload reused after reopening composer',async()=>{
 const s=storage(),uid=randomUUID(),make=()=>createTicketDrafts({storage:s,uuid:randomUUID}),a=make().open(uid,'new'),file={name:'fixture.txt',size:12},calls=[],attachment=randomUUID();a.selectFile(file);
 await assert.rejects(a.attachment(file,async(f,key)=>{calls.push(key);throw Error('lost response')},async()=> 'digest'),/lost response/);
 const b=make().open(uid,'new');await assert.rejects(b.attachment(null,()=>{},()=>{}),/重新选择/);
 await b.attachment(file,async(f,key)=>{calls.push(key);return [attachment]},async()=> 'digest');assert.equal(calls[0],calls[1]);const c=make().open(uid,'new');assert.equal((await c.attachment(null,()=>assert.fail(),()=>assert.fail()))[0],attachment);
});
test('different file requires reselect, no accidental reuse, and oversized files never read',async()=>{
 const s=storage(),a=createTicketDrafts({storage:s,uuid:randomUUID}).open(randomUUID(),'new'),id=randomUUID();await a.attachment({name:'a',size:2},async()=>[id],async()=> 'a');a.selectFile({name:'b',size:3});await assert.rejects(a.attachment(null,()=>{},()=>{}),/重新选择/);await assert.rejects(a.attachment({name:'huge',size:600000},()=>assert.fail(),()=>assert.fail()),/500KB/);
});
test('expired/corrupt drafts reset; disabled session storage falls back to in-memory warning',()=>{
 let now=100000000;const s=storage(),uid=randomUUID(),make=()=>createTicketDrafts({storage:s,uuid:randomUUID,now:()=>now}),a=make().open(uid,'new');a.capture({body:'old'});now+=86400001;assert.equal(make().open(uid,'new').values.body,undefined);s.setItem(s.key(0),'broken');assert.equal(make().open(uid,'new').values.body,undefined);const bad={getItem(){throw Error()},setItem(){throw Error()},removeItem(){throw Error()}},m=createTicketDrafts({storage:bad,uuid:randomUUID}),d=m.open(uid,'new');d.capture({body:'memory'});assert.match(d.note,/刷新会丢失/);assert.equal(m.open(uid,'new').values.body,'memory');
});
test('logout clears every account draft but preserves unrelated session values',()=>{const s=storage(),m=createTicketDrafts({storage:s,uuid:randomUUID});m.open(randomUUID(),'new').capture({body:'one'});m.open(randomUUID(),'new').capture({body:'two'});s.setItem('other','keep');m.clear();assert.equal(s.length,1);assert.equal(s.getItem('other'),'keep')});
test('ticket transport aborts hanging fetch, preserves server errors and explains ambiguous failure',async()=>{
 const timed=createTicketTransport({timeoutMs:5,request:(path,body,{signal})=>new Promise((resolve,reject)=>signal.addEventListener('abort',()=>reject(Error('aborted'))))});await assert.rejects(timed('/tickets',{}),/提交可能已成功/);
 const failed=createTicketTransport({request:async()=>{throw new TypeError('Failed to fetch')}});await assert.rejects(failed('/tickets',{}),/草稿已保留/);
 const serverError=Error('工单已关闭'),rejected=createTicketTransport({request:async()=>{throw serverError}});await assert.rejects(rejected('/tickets',{}),e=>e===serverError);
 const accepted=createTicketTransport({request:async()=>({id:'receipt'})});assert.equal((await accepted('/tickets',{})).id,'receipt');
});

const testFile=(name,body='plain report')=>({name,size:Buffer.byteLength(body),type:'text/plain',body});
const fingerprint=async f=>f.name+':'+f.type+':'+f.body;
const uploadTo=(b,u)=>(async(f,requestKey)=>[b.attachment(u,{name:f.name,mime:f.type,base64:Buffer.from(f.body).toString('base64'),requestKey}).id]);
test('five-file draft preserves confirmed uploads when a later response is lost and creates one ticket',async t=>{
 const {s,b,u}=setup(t),st=storage(),make=()=>createTicketDrafts({storage:st,uuid:randomUUID}).open(u.id,'new');
 const files=Array.from({length:5},(_,i)=>testFile(`report-${i}.txt`));let d=make();d.capture({title:'five reports',body:'preserve text'});d.selectFiles(files);
 const upload=uploadTo(b,u);let n=0;
 await assert.rejects(d.attachments(async(f,key)=>{const ids=await upload(f,key);if(++n===3)throw Error('lost third response');return ids},fingerprint),/lost third/);
 assert.equal(s.records('attachment').length,3);d=make();assert.equal(d.values.body,'preserve text');
 await assert.rejects(d.attachments(upload,fingerprint),/report-2/);
 d.selectFiles(files.slice(2));const ids=await d.attachments(upload,fingerprint);assert.equal(ids.length,5);assert.equal(s.records('attachment').length,5);
 const payload={...input(),requestKey:d.requestKey,attachments:ids},ticket=b.createTicket(u,payload);assert.equal(b.createTicket(u,payload).id,ticket.id);assert.equal(b.ticket(u,ticket.id).messages[0].attachments.length,5);
 for(const id of ids)assert.equal(Buffer.from(b.getAttachment(u,id).base64,'base64').toString(),'plain report');
});
test('batch limits reject whole selection before reading or uploading and leave existing files intact',()=>{
 const d=createTicketDrafts({storage:storage(),uuid:randomUUID}).open(randomUUID(),'new');d.selectFiles([testFile('one.txt')]);
 assert.throws(()=>d.selectFiles(Array.from({length:5},(_,i)=>testFile(`more-${i}.txt`))),/最多5/);assert.equal(d.attachmentEntries.length,1);
 assert.throws(()=>d.selectFiles([testFile('two.txt'),{name:'large.txt',size:512001}]),/500KB/);assert.equal(d.attachmentEntries.length,1);
});
test('removing one uploaded batch file deletes only that unused object and keeps all text and other receipts',async t=>{
 const {s,b,u}=setup(t),d=createTicketDrafts({storage:storage(),uuid:randomUUID}).open(u.id,'new');d.capture({body:'keep body'});d.selectFiles([testFile('a.txt'),testFile('b.txt')]);await d.attachments(uploadTo(b,u),fingerprint);
 const [a,bb]=d.attachmentEntries;await d.removeAttachmentAt(a.localId,id=>b.discardAttachment(u,id));assert.equal(s.records('attachment').length,1);assert.equal(d.values.body,'keep body');assert.equal((await d.attachments(()=>assert.fail(),fingerprint))[0],bb.id);
 d.selectFiles([testFile('a.txt')]);await d.attachments(uploadTo(b,u),fingerprint);assert.equal(s.records('attachment').length,2);assert.notEqual(d.attachmentEntries[1].id,a.id);
});
test('a submitted attachment cannot be removed and the batch receipt remains available for retry',async t=>{
 const {b,u}=setup(t),d=createTicketDrafts({storage:storage(),uuid:randomUUID}).open(u.id,'new');d.selectFiles([testFile('proof.txt')]);const ids=await d.attachments(uploadTo(b,u),fingerprint);b.createTicket(u,{...input(),attachments:ids});
 await assert.rejects(d.removeAttachmentAt(d.attachmentEntries[0].localId,id=>b.discardAttachment(u,id)),/已提交/);assert.equal(d.attachmentEntries.length,1);assert.equal(d.attachmentEntries[0].id,ids[0]);
});
test('same-name changed content after reopening gets a new upload receipt and keeps the other files',async t=>{
 const {b,u}=setup(t),st=storage(),make=()=>createTicketDrafts({storage:st,uuid:randomUUID}).open(u.id,'new');let d=make();d.selectFiles([testFile('same.txt','old'),testFile('keep.txt','keep')]);const first=await d.attachments(uploadTo(b,u),fingerprint);
 d=make();d.selectFiles([testFile('same.txt','new')]);const next=await d.attachments(uploadTo(b,u),fingerprint);assert.equal(next.length,2);assert.notEqual(next[0],first[0]);assert.equal(next[1],first[1]);
});
test('legacy single-file draft is migrated without losing its uploaded receipt or retry key',async t=>{
 const {b,u}=setup(t),st=storage(),make=()=>createTicketDrafts({storage:st,uuid:randomUUID}).open(u.id,'new');let d=make();const file=testFile('legacy.txt');await d.attachment(file,uploadTo(b,u),fingerprint);const old=d.attachmentID;d=make();assert.equal((await d.attachments(()=>assert.fail(),fingerprint))[0],old);
 const st2=storage(),make2=()=>createTicketDrafts({storage:st2,uuid:randomUUID}).open(u.id,'reply:'+u.id);d=make2();let key;await assert.rejects(d.attachment(file,async(f,k)=>{key=k;throw Error('lost')},fingerprint));d=make2();d.selectFiles([file]);assert.equal(d.attachmentEntries.length,1);await d.attachments(async(f,k)=>{assert.equal(k,key);return uploadTo(b,u)(f,k)},fingerprint);
});
