import test from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync,createPublicKey,sign} from 'node:crypto';
import {mkdtempSync,mkdirSync,readFileSync,writeFileSync,rmSync,symlinkSync,linkSync,existsSync,statSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,dirname,resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';
import {createPackage,verifyPackage,updateKeyID,magic} from '../Business/src/update-package.mjs';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const paths=['Contents/Info.plist','Contents/MacOS/Chenglu','Contents/MacOS/ChengluHelper','Contents/MacOS/ChengluCLI','Contents/MacOS/ChengluUpdater','Contents/Resources/node','Contents/Resources/mihomo','Contents/Resources/update-public-key.b64'];
function setup(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-release-'));t.after(()=>rmSync(folder,{recursive:true,force:true}));
 const pair=generateKeyPairSync('ed25519'),raw=createPublicKey(pair.privateKey).export({format:'der',type:'spki'}).subarray(-32),app=join(folder,'fixture.app');
 for(const path of paths){const file=join(app,path);mkdirSync(dirname(file),{recursive:true,mode:0o700});writeFileSync(file,path.endsWith('.b64')?raw.toString('base64'):'fixture:'+path,{mode:path.includes('/MacOS/')||path.endsWith('/node')||path.endsWith('/mihomo')?0o755:0o644})}
 const now=Math.floor(Date.now()/1000),meta={bundleID:'com.fengyu.chenglu.qa',platform:'macos',architecture:'arm64',version:'0.2.1',build:3,minimumOS:14,createdAt:now,expiresAt:now+86400,notes:'本机隔离更新测试'},file=join(folder,'valid.clupdate'),key=join(folder,'public.b64');
 writeFileSync(key,raw.toString('base64'));const result=createPackage(app,file,meta,pair.privateKey,raw);
 return {folder,app,pair,raw,file,key,result};
}
function swift(s,mode='verify',file=s.file,extra=[]){return spawnSync(join(root,'.build/update-probe'),[mode,file,s.key,...extra],{encoding:'utf8'})}
function mutate(s,name,fn){
 const original=readFileSync(s.file),length=original.readUInt32BE(8),body=original.subarray(12+length),m=structuredClone(s.result.manifest);fn(m);
 const payload=Buffer.from(JSON.stringify(m)),env=Buffer.from(JSON.stringify({payload:payload.toString('base64'),signature:sign(null,payload,s.pair.privateKey).toString('base64'),keyId:updateKeyID(s.raw)})),header=Buffer.alloc(12);magic.copy(header);header.writeUInt32BE(env.length,8);
 const file=join(s.folder,name+'.clupdate');writeFileSync(file,Buffer.concat([header,env,body]));return file;
}
test('Node publisher and Swift client verify and extract identical signed bytes',t=>{
 const s=setup(t);assert.equal(verifyPackage(s.file,s.raw).manifest.build,3);assert.equal(swift(s).status,0);
 const destination=join(s.folder,'staged.app');assert.equal(swift(s,'extract',s.file,[destination]).status,0);
 for(const path of paths){assert.deepEqual(readFileSync(join(destination,path)),readFileSync(join(s.app,path)));assert.equal(statSync(join(destination,path)).mode&0o777,statSync(join(s.app,path)).mode&0o777)}
});
test('wrong signing key and tampered body are rejected without extraction residue',t=>{
 const s=setup(t),other=generateKeyPairSync('ed25519').publicKey.export({format:'der',type:'spki'}).subarray(-32);
 assert.throws(()=>verifyPackage(s.file,other));const old=readFileSync(s.key);writeFileSync(s.key,other.toString('base64'));assert.notEqual(swift(s).status,0);writeFileSync(s.key,old);
 const bytes=readFileSync(s.file);bytes[bytes.length-1]^=1;const corrupt=join(s.folder,'corrupt.clupdate');writeFileSync(corrupt,bytes);
 assert.throws(()=>verifyPackage(corrupt,s.raw),/digest/);const target=join(s.folder,'rejected.app');assert.notEqual(swift(s,'extract',corrupt,[target]).status,0);assert(!existsSync(target));
});
test('signed traversal, absolute paths, case collisions and file-directory conflicts are rejected',t=>{
 const s=setup(t);
 for(const [name,change] of [['traversal',m=>m.files[0].path='Contents/../outside'],['absolute',m=>m.files[0].path='/tmp/outside'],['case',m=>m.files.push({...m.files[0],path:m.files[0].path.toUpperCase()})],['prefix',m=>m.files.push({...m.files[0],path:'Contents/MacOS'})]]){
  const file=mutate(s,name,change);assert.throws(()=>verifyPackage(file,s.raw));assert.notEqual(swift(s,'verify',file).status,0);
 }
});
test('truncation and appended bytes fail in both runtimes',t=>{
 const s=setup(t),bytes=readFileSync(s.file);
 for(const [name,body] of [['short',bytes.subarray(0,-1)],['long',Buffer.concat([bytes,Buffer.from('unexpected')])]]){const file=join(s.folder,name+'.clupdate');writeFileSync(file,body);assert.throws(()=>verifyPackage(file,s.raw));assert.notEqual(swift(s,'verify',file).status,0)}
});
test('expired, foreign-platform and ambiguous manifests fail despite a valid publisher signature',t=>{
 const s=setup(t);
 for(const [name,change] of [['expiry',m=>m.expiresAt=m.createdAt-1],['platform',m=>m.platform='windows'],['unknown',m=>m.script='anything'],['fractional',m=>m.build=3.5],['fields',m=>m.files[0].mode=0o4755]]){const file=mutate(s,name,change);assert.throws(()=>verifyPackage(file,s.raw));assert.notEqual(swift(s,'verify',file).status,0)}
});
test('Swift upgrade gate enforces bundle, build floor, semantic version and OS',t=>{
 const s=setup(t),valid=['com.fengyu.chenglu.qa','2','0.2.0','3','14'];assert.equal(swift(s,'upgrade',s.file,valid).status,0);
 for(const args of [['com.fengyu.chenglu','2','0.2.0','3','14'],['com.fengyu.chenglu.qa','3','0.2.1','3','14'],['com.fengyu.chenglu.qa','2','0.3.0','3','14'],['com.fengyu.chenglu.qa','2','0.2.0','4','14'],['com.fengyu.chenglu.qa','2','0.2.0','3','13']])assert.notEqual(swift(s,'upgrade',s.file,args).status,0);
});
test('existing extraction destination is preserved and source links are rejected',t=>{
 const s=setup(t),target=join(s.folder,'existing.app');mkdirSync(target);writeFileSync(join(target,'keep'),'preserved');assert.notEqual(swift(s,'extract',s.file,[target]).status,0);assert.equal(readFileSync(join(target,'keep'),'utf8'),'preserved');
 symlinkSync(join(s.app,paths[0]),join(s.app,'Contents/link'));assert.throws(()=>createPackage(s.app,join(s.folder,'link.clupdate'),s.result.manifest,s.pair.privateKey,s.raw),/Links/);rmSync(join(s.app,'Contents/link'));
 linkSync(join(s.app,paths[0]),join(s.app,'Contents/hardlink'));assert.throws(()=>createPackage(s.app,join(s.folder,'hard.clupdate'),s.result.manifest,s.pair.privateKey,s.raw),/Links/);
});
