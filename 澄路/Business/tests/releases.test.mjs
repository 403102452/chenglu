import test from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync} from 'node:crypto';
import {mkdtempSync,mkdirSync,writeFileSync,readFileSync,rmSync,readdirSync,symlinkSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,dirname} from 'node:path';
import {createServer} from '../src/server.mjs';
import {createPackage} from '../src/update-package.mjs';

async function setup(t,{configured=true}={}) {
 const dir=mkdtempSync(join(tmpdir(),'chenglu-release-http-')),pair=generateKeyPairSync('ed25519'),key=pair.publicKey.export({format:'der',type:'spki'}).subarray(-32);
 const app=createServer({folder:join(dir,'data'),port:0,updatePublicKey:configured?key:null});
 const password='Release-test-password-42',admin=app.business.createUser({email:'publisher@example.test',password}),user=app.business.createUser({email:'customer@example.test',password});
 app.store.run("UPDATE users SET role='admin' WHERE id=?",admin.id);
 const token=app.business.login({email:admin.email,password}).token,userToken=app.business.login({email:user.email,password}).token;
 await new Promise((resolve,reject)=>{app.server.once('error',reject);app.server.listen(0,'127.0.0.1',resolve)});
 t.after(async()=>{await new Promise(resolve=>app.server.close(resolve));app.store.close();rmSync(dir,{recursive:true,force:true})});
 const base='http://127.0.0.1:'+app.server.address().port;
 async function call(path,body,auth=token,headers={}){const response=await fetch(base+'/api'+path,{method:body===undefined?'GET':'POST',headers:{'Content-Type':Buffer.isBuffer(body)?'application/octet-stream':'application/json',...(auth?{Authorization:'Bearer '+auth}:{}),...headers},body:Buffer.isBuffer(body)?body:body===undefined?undefined:JSON.stringify(body)});return {status:response.status,value:await response.json()}}
 function pack(build=3,version='0.2.1',signer=pair) {
  const bundle=join(dir,'fixture-'+build+'.app'),raw=signer.publicKey.export({format:'der',type:'spki'}).subarray(-32);
  for(const name of ['Contents/Info.plist','Contents/MacOS/Chenglu','Contents/MacOS/ChengluHelper','Contents/MacOS/ChengluCLI','Contents/MacOS/ChengluUpdater','Contents/Resources/node','Contents/Resources/mihomo','Contents/Resources/update-public-key.b64']){mkdirSync(dirname(join(bundle,name)),{recursive:true});writeFileSync(join(bundle,name),name.endsWith('.b64')?raw.toString('base64'):'fixture '+build,{mode:0o755})}
  const now=Date.now()/1000,file=join(dir,'release-'+build+'.clupdate');createPackage(bundle,file,{bundleID:'com.fengyu.chenglu.qa',platform:'macos',architecture:'arm64',version,build,minimumOS:14,createdAt:now,expiresAt:now+86400,notes:'隔离测试包，不可执行'},signer.privateKey,raw);return readFileSync(file);
 }
 return {...app,dir,base,call,pack,token,userToken};
}
test('HTTP publish, public feed, exact download, withdrawal and replay floor survive restart',async t=>{
 const s=await setup(t),bytes=s.pack();
 assert.equal((await s.call('/updates/latest?bundleID=com.fengyu.chenglu.qa',undefined,'')).value.data,null);
 const published=await s.call('/admin/updates/upload',bytes);assert.equal(published.status,200);const id=published.value.data.id;
 const feed=(await s.call('/updates/latest?bundleID=com.fengyu.chenglu.qa',undefined,'')).value.data;assert.equal(feed.sha256,id);assert.equal(feed.size,bytes.length);
 const asset=await fetch(s.base+feed.path);assert.equal(asset.status,200);assert.deepEqual(Buffer.from(await asset.arrayBuffer()),bytes);
 assert.equal((await s.call('/admin/updates/withdraw',{id})).status,200);
 assert.equal((await fetch(s.base+feed.path)).status,404);assert.equal((await s.call('/updates/latest?bundleID=com.fengyu.chenglu.qa')).value.data,null);
 assert.equal((await s.call('/admin/updates/upload',bytes)).status,409);
 assert.equal((await s.call('/admin/updates/upload',s.pack(4,'0.1.9'))).status,409);
 assert.equal((await s.call('/admin/updates/upload',s.pack(5,'0.2.2'))).status,200);
 const {Store}=await import('../src/store.mjs'),{Business}=await import('../src/service.mjs'),{Releases}=await import('../src/releases.mjs');
 const reopened=new Store(join(s.dir,'data'));try {assert.equal(new Releases(reopened,new Business(reopened),null).rows().length,2)}finally{reopened.close()}
 assert.equal(s.store.all("SELECT * FROM audit WHERE action LIKE 'update.%'").length,3);
});
test('publisher privileges, origin, file format and missing key are enforced',async t=>{
 const s=await setup(t),bytes=s.pack();
 assert.equal((await s.call('/admin/updates/upload',bytes,'')).status,401);
 assert.equal((await s.call('/admin/updates/upload',bytes,s.userToken)).status,403);
 assert.equal((await s.call('/admin/updates',undefined,s.userToken)).status,403);
 assert.equal((await s.call('/admin/updates/upload',bytes,s.token,{Origin:'https://attacker.example'})).status,403);
 assert.equal((await s.call('/admin/updates/upload',{})).status,415);
 assert.equal((await s.call('/admin/updates/withdraw',{id:'../../escape'})).status,404);
 assert.equal((await s.call('/updates/latest?bundleID=foreign.bundle')).status,400);
 const noKey=await setup(t,{configured:false});assert.equal((await noKey.call('/admin/updates')).value.data.configured,false);assert.equal((await noKey.call('/admin/updates/upload',bytes)).status,503);
});
test('invalid signatures and contents leave neither release records nor uploaded files',async t=>{
 const s=await setup(t),wrong=s.pack(3,'0.2.1',generateKeyPairSync('ed25519'));
 assert.equal((await s.call('/admin/updates/upload',wrong)).status,400);
 const bytes=s.pack(4);bytes[bytes.length-1]^=1;assert.equal((await s.call('/admin/updates/upload',bytes)).status,400);
 assert.equal((await s.call('/admin/updates')).value.data.releases.length,0);assert.deepEqual(readdirSync(join(s.dir,'data/releases')),[]);
});
test('download refuses modified and symlinked stored packages',async t=>{
 const s=await setup(t),bytes=s.pack(),result=await s.call('/admin/updates/upload',bytes),id=result.value.data.id,file=join(s.dir,'data/releases',id+'.clupdate');
 const modified=Buffer.from(bytes);modified[modified.length-1]^=1;writeFileSync(file,modified);
 assert.equal((await fetch(s.base+'/api/updates/packages/'+id)).status,409);
 const other=join(s.dir,'original');writeFileSync(other,bytes);rmSync(file);symlinkSync(other,file);
 assert.equal((await fetch(s.base+'/api/updates/packages/'+id)).status,409);
});
