import {randomUUID} from 'node:crypto';
import {mkdirSync,lstatSync,openSync,writeSync,closeSync,fsyncSync,renameSync,unlinkSync,existsSync} from 'node:fs';
import {join} from 'node:path';
import {Fault} from './service.mjs';
import {verifyPackage,maximumPackage,updateKeyID} from './update-package.mjs';
export class Releases {
 constructor(store,business,publicKey){this.store=store;this.business=business;this.key=publicKey;this.folder=join(store.folder,'releases')}
 ready(){if(!Buffer.isBuffer(this.key)||this.key.length!==32)throw new Fault(503,'尚未配置内置更新公钥；不能从上传内容建立信任')}
 directory(){if(!existsSync(this.folder))mkdirSync(this.folder,{mode:0o700});const s=lstatSync(this.folder);if(!s.isDirectory()||s.isSymbolicLink()||s.uid!==process.getuid()||(s.mode&0o077))throw new Fault(409,'更新目录的归属或权限不正确')}
 rows(){return this.store.records('release').map(r=>({id:r.id,...r.data,created:r.created}))}
 list(user){this.business.admin(user);const configured=Buffer.isBuffer(this.key)&&this.key.length===32;return {configured,keyID:configured?updateKeyID(this.key):null,releases:this.rows().map(({envelope,...row})=>row)}}
 latest(bundleID){this.ready();if(!['com.fengyu.chenglu','com.fengyu.chenglu.qa','com.fengyu.chenglu.recovery'].includes(bundleID))throw new Fault(400,'客户端标识不正确');const row=this.rows().filter(r=>r.bundleID===bundleID&&r.published&&r.expiresAt>Date.now()/1000).sort((a,b)=>b.build-a.build)[0];if(!row)return null;return {envelope:row.envelope,sha256:row.id,size:row.size,path:'/api/updates/packages/'+row.id}}
 async upload(request,user){
  this.business.admin(user);this.ready();this.directory();
  if(request.headers['content-type']!=='application/octet-stream')throw new Fault(415,'需要原始签名更新包');
  const length=Number(request.headers['content-length']);if(!Number.isSafeInteger(length)||length<12||length>maximumPackage)throw new Fault(413,'更新包长度无效或超过限制');
  if(this.uploading)throw new Fault(409,'另一个更新包正在上传，请稍后重试');
  const temporary=join(this.folder,'.upload-'+randomUUID()),fd=openSync(temporary,'wx',0o600);let count=0,closed=false,asset=null,newAsset=false;
  this.uploading=true;
  try{
   for await(const chunk of request){count+=chunk.length;if(count>length||count>maximumPackage)throw new Fault(413,'更新包超过声明长度');let offset=0;while(offset<chunk.length)offset+=writeSync(fd,chunk,offset,chunk.length-offset)}
   if(count!==length)throw new Fault(400,'更新包上传不完整');fsyncSync(fd);closeSync(fd);closed=true;
   let checked;try{checked=verifyPackage(temporary,this.key)}catch{throw new Fault(400,'更新包签名、内容或清单验证失败')}
   const m=checked.manifest,rows=this.rows(),previous=rows.filter(r=>r.bundleID===m.bundleID),floor=Math.max(0,...previous.map(r=>r.build));
   if(m.build<=floor)throw new Fault(409,'构建编号必须高于历史发布版本，撤下版本也不能重放');
   const last=previous.sort((a,b)=>b.build-a.build)[0];
   if(last){const a=m.version.split('.').map(Number),b=last.version.split('.').map(Number);for(let i=0;i<3;i++){if(a[i]<b[i])throw new Fault(409,'不能发布更低的软件版本');if(a[i]>b[i])break}}
   const published=rows.filter(r=>r.published);if(published.length>=12||published.reduce((n,r)=>n+r.size,0)+checked.size>2*1024*1024*1024)throw new Fault(409,'本机发布存储已达上限，请先撤下不再提供的更新');
   asset=join(this.folder,checked.sha256+'.clupdate');if(existsSync(asset))throw new Fault(409,'存在同名更新文件，请检查发布目录');renameSync(temporary,asset);newAsset=true;
   this.store.transaction(()=>{this.store.record('release',checked.sha256,null,{bundleID:m.bundleID,version:m.version,build:m.build,size:checked.size,notes:m.notes,expiresAt:m.expiresAt,published:true,keyID:updateKeyID(this.key),envelope:checked.envelope});this.store.audit(user.id,'update.publish',checked.sha256,{bundleID:m.bundleID,version:m.version,build:m.build})});newAsset=false;
   return {id:checked.sha256,bundleID:m.bundleID,version:m.version,build:m.build,size:checked.size};
  }finally{this.uploading=false;if(!closed)closeSync(fd);try{unlinkSync(temporary)}catch{}if(newAsset&&asset)try{unlinkSync(asset)}catch{}}
 }
 withdraw(user,id){
  this.business.admin(user);if(typeof id!=='string'||!/^[a-f0-9]{64}$/.test(id))throw new Fault(404,'发布记录不存在');this.directory();const row=this.store.recordByID('release',id);if(!row)throw new Fault(404,'发布记录不存在');
  this.store.transaction(()=>{this.store.record('release',id,null,{...row.data,published:false});this.store.audit(user.id,'update.withdraw',id,{build:row.data.build})});
  // Stop serving first. A file cleanup failure must not republish the release.
  try{unlinkSync(join(this.folder,id+'.clupdate'))}catch(error){if(error.code!=='ENOENT')return {ok:true,fileRetained:true}}
  return {ok:true,fileRetained:false};
 }
 asset(id){this.ready();if(!/^[a-f0-9]{64}$/.test(id))throw new Fault(404,'更新文件不存在');const row=this.store.recordByID('release',id);if(!row?.data.published||row.data.expiresAt<=Date.now()/1000)throw new Fault(404,'更新已经撤下或过期');this.directory();const file=join(this.folder,id+'.clupdate');try{const s=lstatSync(file);if(!s.isFile()||s.isSymbolicLink()||s.nlink!==1||s.uid!==process.getuid())throw new Error();const checked=verifyPackage(file,this.key);if(checked.sha256!==id)throw new Error();return {file,size:checked.size}}catch{throw new Fault(409,'更新文件完整性验证失败，停止提供下载')}}
}
