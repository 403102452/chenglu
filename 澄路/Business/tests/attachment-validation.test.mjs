import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {createHash,randomUUID} from 'node:crypto';
import {deflateSync} from 'node:zlib';
import {validateAttachment} from '../src/attachment-validation.mjs';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {createServer} from '../src/server.mjs';
import jpeg from '../src/vendor/jpeg-js-0.4.4/index.js';

// Independently construct a minimal PNG, including checksums and scanlines.
function crc(data){let c=0xffffffff;for(const byte of data){c^=byte;for(let n=0;n<8;n++)c=(c>>>1)^((c&1)?0xedb88320:0)}return (c^0xffffffff)>>>0}
function chunk(type,data){const size=Buffer.alloc(4),checksum=Buffer.alloc(4),body=Buffer.concat([Buffer.from(type),data]);size.writeUInt32BE(data.length);checksum.writeUInt32BE(crc(body));return Buffer.concat([size,body,checksum])}
function png({w=2,h=2,raw=Buffer.from([0,255,0,0,255,0,255,0,255,0,0,0,255,255,255,255,255,255]),extra=[],compressed}={}){const header=Buffer.alloc(13);header.writeUInt32BE(w);header.writeUInt32BE(h,4);header[8]=8;header[9]=6;return Buffer.concat([Buffer.from('89504e470d0a1a0a','hex'),chunk('IHDR',header),...extra,chunk('IDAT',compressed||deflateSync(raw)),chunk('IEND',Buffer.alloc(0))])}
const jpg=jpeg.encode({width:2,height:2,data:Buffer.alloc(16,255)},80).data;
const file=(data,mime='image/png',name=mime==='image/png'?'shot.png':mime==='image/jpeg'?'shot.jpg':mime==='application/json'?'report.json':'report.txt')=>({name,mime,base64:data.toString('base64')});
function setup(t){const folder=mkdtempSync(join(tmpdir(),'chenglu-attachments-')),s=new Store(folder),b=new Business(s);t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});const password='attachment-test-password';return {s,b,u:b.createUser({email:'owner@example.test',password}),v:b.createUser({email:'other@example.test',password}),admin:s.get("SELECT * FROM users WHERE role='admin'")}}
test('real PNG and JPEG decode while retaining original bytes and dimensions',()=>{
  for(const [data,mime] of [[png(),'image/png'],[jpg,'image/jpeg']]){const checked=validateAttachment(file(data,mime));assert.deepEqual(checked.image,{width:2,height:2});assert(checked.cleaned.equals(data))}
});
test('signatures alone and disguised MIME cannot be uploaded',()=>{
  for(const [data,mime] of [[Buffer.from('89504e470d0a1a0a','hex'),'image/png'],[Buffer.from('ffd8ffffd9','hex'),'image/jpeg'],[Buffer.from('<svg onload="alert(1)">'),'image/png'],[png(),'image/jpeg']])assert.throws(()=>validateAttachment(file(data,mime)),/图片/);
  assert.throws(()=>validateAttachment({...file(png()),name:'image.txt'}),/扩展名/);
});
test('PNG rejects corrupt CRC, truncated chunks, missing end, appended data and malformed zlib',()=>{
  const good=png(),badCRC=Buffer.from(good);badCRC[29]^=1;
  for(const bad of [badCRC,good.subarray(0,40),good.subarray(0,-12),Buffer.concat([good,Buffer.from('payload')]),png({compressed:Buffer.from('not zlib')})])assert.throws(()=>validateAttachment(file(bad)),/图片/);
});
test('PNG rejects invalid filters, insufficient pixels, oversized dimensions and animation',()=>{
  for(const bad of [png({raw:Buffer.alloc(0)}),png({raw:Buffer.alloc(18,9)}),png({w:100000,h:100000}),png({extra:[chunk('acTL',Buffer.alloc(8))]})])assert.throws(()=>validateAttachment(file(bad)),/图片/);
});
test('JPEG rejects truncation, fabricated end marker and corrupt headers',()=>{
  const badHeader=Buffer.from(jpg);badHeader[0]=0;
  for(const bad of [jpg.subarray(0,-2),jpg.subarray(0,80),Buffer.concat([jpg.subarray(0,100),Buffer.from('ffd9','hex')]),badHeader,Buffer.concat([jpg,Buffer.from('extra')])])assert.throws(()=>validateAttachment(file(bad,'image/jpeg')),/图片/);
});
test('canonical base64, file size, extension and path checks fail before saving',()=>{
  for(const bad of [{...file(png()),base64:'eA'}, {...file(png()),base64:'Zh=='},{...file(png()),base64:'a==='},{...file(png()),name:'../shot.png'},{...file(png()),name:'shot\u0000.png'},file(Buffer.alloc(512001),'text/plain')])assert.throws(()=>validateAttachment(bad));
});
test('UTF-8 and JSON are validated and diagnostic fields are scrubbed',()=>{
  for(const data of [Buffer.from([0xff,0xfe]),Buffer.from('text\x00binary')])assert.throws(()=>validateAttachment(file(data,'text/plain')),/UTF-8|控制字符/);
  assert.throws(()=>validateAttachment(file(Buffer.from('{not json}'),'application/json')),/JSON/);
  const checked=validateAttachment(file(Buffer.from(JSON.stringify({token:'secret-token',ip:'203.0.113.2',note:'help me'})),'application/json'));
  assert(!checked.cleaned.toString().includes('secret-token'));assert(!checked.cleaned.toString().includes('203.0.113.2'));assert.equal(JSON.parse(checked.cleaned).note,'help me');
});
test('invalid files create neither an object nor a successful upload receipt',t=>{
  const {s,b,u}=setup(t);assert.throws(()=>b.attachment(u,{...file(Buffer.from('89504e470d0a1a0a','hex')),requestKey:randomUUID()}),e=>e.status===400);assert.equal(s.records('attachment').length,0);assert.equal(s.records('ticket-submit').length,0);
});
test('verified upload is encrypted, replayed once and readable only by owner or linked ticket participants',t=>{
  const {s,b,u,v,admin}=setup(t),data=png(),input={...file(data),requestKey:randomUUID()},a=b.attachment(u,input);assert.equal(b.attachment(u,input).id,a.id);assert.equal(a.sha256,createHash('sha256').update(data).digest('hex'));assert.equal(a.redacted,false);assert.deepEqual(a.image,{width:2,height:2});assert.equal(s.records('attachment').length,1);assert(!JSON.stringify(s.records('attachment')).includes(input.base64));
  assert.throws(()=>b.getAttachment(v,a.id),/无权/);assert.throws(()=>b.getAttachment(admin,a.id),/无权/);
  const tkt=b.createTicket(u,{category:'建议或其他',title:'图片问题',body:'附截图',attachments:[a.id]});assert.equal(b.getAttachment(admin,a.id).base64,input.base64);assert.throws(()=>b.getAttachment(v,a.id),/无权/);
  const response=b.attachment(admin,file(Buffer.from('support reply'),'text/plain'));b.replyTicket(admin,tkt.id,{body:'已回复',attachments:[response.id]});assert.equal(Buffer.from(b.getAttachment(u,response.id).base64,'base64').toString(),'support reply');assert.throws(()=>b.getAttachment(v,response.id),/无权/);
});
test('vendored decoder files match the verified release manifest and include licenses',()=>{
  const root=new URL('../src/vendor/',import.meta.url),manifest=JSON.parse(readFileSync(new URL('image-codecs.json',root)));
  for(const item of manifest){assert(item.integrity.startsWith('sha512-'));assert(item.files.LICENSE);for(const [path,digest] of Object.entries(item.files))assert.equal(createHash('sha256').update(readFileSync(new URL(item.name+'-'+item.version+'/'+path,root))).digest('hex'),digest)}
});
test('discard is owner-only, cannot remove submitted evidence, and never replays a dead upload receipt',t=>{
  const {s,b,u,v}=setup(t),p={...file(Buffer.from('draft'),'text/plain'),requestKey:randomUUID()},a=b.attachment(u,p);
  assert.throws(()=>b.discardAttachment(v,a.id),/无权|不属于/);b.discardAttachment(u,a.id);assert.equal(s.records('attachment').length,0);assert.throws(()=>b.attachment(u,p),e=>e.status===410);assert.equal(s.records('attachment').length,0);
  const linked=b.attachment(u,{...p,requestKey:randomUUID()});b.createTicket(u,{category:'建议或其他',title:'evidence',body:'saved',attachments:[linked.id]});assert.throws(()=>b.discardAttachment(u,linked.id),e=>e.status===409);assert(b.getAttachment(u,linked.id));
});
test('cleanup removes only this owner expired unused objects and retains submitted attachments',t=>{
  const {s,b,u,v}=setup(t),p=file(Buffer.from('draft'),'text/plain'),a=b.attachment(u,p),linked=b.attachment(u,p),other=b.attachment(v,p);
  b.createTicket(u,{category:'建议或其他',title:'evidence',body:'saved',attachments:[linked.id]});s.run("UPDATE records SET created=? WHERE kind='attachment'",Date.now()-86401000);
  b.attachment(u,p);assert.equal(s.recordByID('attachment',a.id),null);assert(s.recordByID('attachment',linked.id));assert(s.recordByID('attachment',other.id));
});
test('HTTP upload rejects fake PNG, accepts decoded image, serves preview asset and enforces read/discard ownership',async t=>{
  const folder=mkdtempSync(join(tmpdir(),'chenglu-attachment-http-')),app=createServer({folder,port:0});
  t.after(async()=>{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));app.store.close();rmSync(folder,{recursive:true,force:true})});
  await new Promise(resolve=>app.server.listen(0,'127.0.0.1',resolve));const base='http://127.0.0.1:'+app.server.address().port;
  const password='attachment-http-password',u=app.business.createUser({email:'http-owner@example.test',password}),v=app.business.createUser({email:'http-other@example.test',password});
  const token=app.business.login({email:u.email,password}).token,other=app.business.login({email:v.email,password}).token;
  const call=async(path,body,bearer=token)=>{const r=await fetch(base+'/api'+path,{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+bearer},body:JSON.stringify(body)});return {status:r.status,...await r.json()}};
  const forged=await call('/attachments',file(Buffer.from('89504e470d0a1a0a','hex')));assert.equal(forged.status,400);assert.equal(app.store.records('attachment').length,0);
  const input={...file(png()),requestKey:randomUUID()},a=await call('/attachments',input);assert.equal(a.status,200);assert.equal(a.data.image.width,2);assert.equal((await call('/attachments',input)).data.id,a.data.id);
  assert.equal((await call('/attachments/read',{attachmentId:a.data.id},other)).status,403);assert.equal((await call('/attachments/discard',{attachmentId:a.data.id},other)).status,403);
  assert.equal((await call('/attachments/read',{attachmentId:a.data.id})).data.base64,input.base64);
  const asset=await fetch(base+'/attachment-preview.js');assert.equal(asset.status,200);assert.match(asset.headers.get('content-type'),/javascript/);assert.match(await asset.text(),/bindAttachmentPreview/);
  assert.equal((await call('/attachments/discard',{attachmentId:a.data.id})).status,200);assert.equal((await call('/attachments/read',{attachmentId:a.data.id})).status,404);
});
