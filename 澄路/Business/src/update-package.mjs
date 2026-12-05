import {createHash,createPublicKey,sign,verify,randomUUID} from 'node:crypto';
import {openSync,closeSync,readSync,writeSync,fstatSync,lstatSync,readdirSync,renameSync,unlinkSync,fsyncSync} from 'node:fs';
import {join,dirname} from 'node:path';
export const magic=Buffer.from('CHLUPD01');
const sha=data=>createHash('sha256').update(data).digest('hex');
export const updateKeyID=key=>sha(key).slice(0,16);
export const maximumPackage=513*1024*1024;
function need(value,message){if(!value)throw new Error(message)}
const plain=o=>o&&typeof o==='object'&&!Array.isArray(o);
function exact(o,keys){need(plain(o)&&Object.keys(o).sort().join('|')===keys.slice().sort().join('|'),'Unknown update fields')}
const required=['Contents/Info.plist','Contents/MacOS/Chenglu','Contents/MacOS/ChengluHelper','Contents/MacOS/ChengluCLI','Contents/MacOS/ChengluUpdater','Contents/Resources/node','Contents/Resources/mihomo','Contents/Resources/update-public-key.b64'];
export function validateManifest(m,now=Date.now()/1000){
 exact(m,['format','bundleID','platform','architecture','version','build','minimumOS','createdAt','expiresAt','notes','files']);
 need(m.format==='chenglu-update-v1'&&['com.fengyu.chenglu','com.fengyu.chenglu.qa','com.fengyu.chenglu.recovery'].includes(m.bundleID)&&m.platform==='macos'&&m.architecture==='arm64','Wrong update target');
 need(typeof m.version==='string'&&/^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})$/.test(m.version)&&Number.isSafeInteger(m.build)&&m.build>=1&&m.build<=2000000000&&Number.isInteger(m.minimumOS)&&m.minimumOS>=14&&m.minimumOS<=100,'Wrong update version');
 need(Number.isFinite(m.createdAt)&&Number.isFinite(m.expiresAt)&&m.createdAt<=now+300&&m.expiresAt>now&&m.expiresAt>m.createdAt&&m.expiresAt-m.createdAt<=90*86400,'Expired or future update');
 need(typeof m.notes==='string'&&Buffer.byteLength(m.notes)<=6000&&Array.isArray(m.files)&&m.files.length>0&&m.files.length<=4096,'Invalid update metadata');
 const paths=new Set();let total=0;
 for(const f of m.files){
  exact(f,['path','size','sha256','executable']);
  need(typeof f.path==='string'&&Buffer.byteLength(f.path)<=240&&f.path.startsWith('Contents/')&&/^[A-Za-z0-9_./-]+$/.test(f.path)&&f.path.split('/').every(p=>p&&p!=='.'&&p!=='..'),'Unsafe update path');
  need(!paths.has(f.path.toLowerCase()),'Duplicate update path');paths.add(f.path.toLowerCase());
  need(Number.isSafeInteger(f.size)&&f.size>=0&&f.size<=256*1024*1024&&typeof f.sha256==='string'&&/^[a-f0-9]{64}$/.test(f.sha256)&&typeof f.executable==='boolean','Invalid update file');
  total+=f.size;need(total<=512*1024*1024,'Update too large');
 }
 for(const p of paths){const parts=p.split('/');parts.pop();while(parts.length){need(!paths.has(parts.join('/')),'File directory conflict');parts.pop()}}
 need(required.every(p=>m.files.some(f=>f.path===p)),'Missing app components');
 need(required.filter(p=>p.startsWith('Contents/MacOS/')||p.endsWith('/node')||p.endsWith('/mihomo')).every(p=>m.files.some(f=>f.path===p&&f.size>0&&f.executable)),'Missing executable components');
 return total;
}
function read(fd,size,position){const out=Buffer.alloc(size);let done=0;while(done<size){const n=readSync(fd,out,done,size-done,position+done);need(n>0,'Truncated update');done+=n}return out}
function write(fd,data){let offset=0;while(offset<data.length){const n=writeSync(fd,data,offset,data.length-offset);need(n>0,'Cannot write package');offset+=n}}
function publicObject(raw){need(Buffer.isBuffer(raw)&&raw.length===32,'Invalid update public key');return createPublicKey({key:Buffer.concat([Buffer.from('302a300506032b6570032100','hex'),raw]),format:'der',type:'spki'})}
export function verifyPackage(file,publicKey,{now=Date.now()/1000}={}){
 const before=lstatSync(file);need(before.isFile()&&!before.isSymbolicLink(),'Update must be a regular file');
 const fd=openSync(file,'r');try{
  const stat=fstatSync(fd);need(stat.dev===before.dev&&stat.ino===before.ino&&stat.size>=12&&stat.size<=maximumPackage,'Invalid update size or identity');
  const prefix=read(fd,12,0);need(prefix.subarray(0,8).equals(magic),'Wrong update format');
  const size=prefix.readUInt32BE(8);need(size>0&&size<=1024*1024,'Invalid manifest size');
  const envelope=JSON.parse(read(fd,size,12).toString('utf8'));exact(envelope,['payload','signature','keyId']);
  need(typeof envelope.payload==='string'&&typeof envelope.signature==='string'&&envelope.keyId===updateKeyID(publicKey),'Wrong signing key');
  const payload=Buffer.from(envelope.payload,'base64'),signature=Buffer.from(envelope.signature,'base64');
  need(payload.length<=512*1024&&signature.length===64&&verify(null,payload,publicObject(publicKey),signature),'Update signature rejected');
  const manifest=JSON.parse(payload.toString('utf8')),total=validateManifest(manifest,now);
  need(12+size+total===stat.size,'Update length mismatch');
  let position=12+size;
  for(const f of manifest.files){const hash=createHash('sha256');let remaining=f.size;while(remaining){const chunk=read(fd,Math.min(remaining,1024*1024),position);hash.update(chunk);remaining-=chunk.length;position+=chunk.length}need(hash.digest('hex')===f.sha256,'Update file digest rejected')}
  const hash=createHash('sha256');let offset=0;while(offset<stat.size){const chunk=read(fd,Math.min(stat.size-offset,1024*1024),offset);hash.update(chunk);offset+=chunk.length}
  return {manifest,envelope,sha256:hash.digest('hex'),size:stat.size};
 }finally{closeSync(fd)}
}
export function createPackage(app,output,metadata,privateKey,publicKey){
 const paths=[];
 function walk(relative){for(const entry of readdirSync(join(app,relative),{withFileTypes:true}).sort((a,b)=>a.name.localeCompare(b.name,'en'))){
  if(entry.name==='.DS_Store')continue;
  const p=relative+'/'+entry.name,st=lstatSync(join(app,p));
  need(!st.isSymbolicLink()&&st.nlink===1||st.isDirectory(),'Links are not permitted in update bundles');
  if(st.isDirectory())walk(p);else{need(st.isFile(),'Special files are not permitted');paths.push(p)}
 }}
 need(lstatSync(app).isDirectory()&&!lstatSync(app).isSymbolicLink(),'App must be a real directory');
 const contents=lstatSync(join(app,'Contents'));need(contents.isDirectory()&&!contents.isSymbolicLink(),'App Contents must be a real directory');walk('Contents');
 const files=paths.map(path=>{const fd=openSync(join(app,path),'r');try{const st=fstatSync(fd),hash=createHash('sha256');let offset=0;while(offset<st.size){const chunk=read(fd,Math.min(st.size-offset,1024*1024),offset);hash.update(chunk);offset+=chunk.length}return {path,size:st.size,sha256:hash.digest('hex'),executable:!!(st.mode&0o111)}}finally{closeSync(fd)}});
 const manifest={format:'chenglu-update-v1',...metadata,files};validateManifest(manifest);
 const payload=Buffer.from(JSON.stringify(manifest));need(payload.length<=512*1024,'Manifest too large');
 const envelope={payload:payload.toString('base64'),signature:sign(null,payload,privateKey).toString('base64'),keyId:updateKeyID(publicKey)};
 const header=Buffer.from(JSON.stringify(envelope)),prefix=Buffer.alloc(12);magic.copy(prefix);prefix.writeUInt32BE(header.length,8);
 const temp=join(dirname(output),'.update-'+randomUUID()+'.tmp'),fd=openSync(temp,'wx',0o600);let complete=false;
 try{
  try{write(fd,prefix);write(fd,header);for(const entry of files){const input=openSync(join(app,entry.path),'r');try{let offset=0;while(offset<entry.size){const chunk=read(input,Math.min(entry.size-offset,1024*1024),offset);write(fd,chunk);offset+=chunk.length}}finally{closeSync(input)}}fsyncSync(fd)}finally{closeSync(fd)}
  const result=verifyPackage(temp,publicKey);renameSync(temp,output);complete=true;return result;
 }finally{if(!complete)try{unlinkSync(temp)}catch{}}
}
