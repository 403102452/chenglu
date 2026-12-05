import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import {mkdtempSync,writeFileSync,rmSync,existsSync,symlinkSync,chmodSync,linkSync,mkdirSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {generateKeyPairSync} from 'node:crypto';
import {createWebsiteGateway,readAuthority} from '../src/website-gateway.mjs';
import {createServer} from '../src/server.mjs';

test('required website edition rejects absent or dangling config before creating a local store',()=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-required-'));try{
  assert.throws(()=>createServer({folder,requireAuthority:true}),/官网授权配置/);
  symlinkSync(join(folder,'missing.json'),join(folder,'website-authority.json'));
  assert.throws(()=>createServer({folder}));assert.equal(existsSync(join(folder,'secrets.json')),false);
 }finally{rmSync(folder,{recursive:true,force:true})}
});
test('authority accepts one private regular file and rejects links, public mode, directories and oversized data',()=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-authority-file-')),file=join(folder,'website-authority.json'),backup=join(folder,'source.json');
 const value=JSON.stringify({origin:'https://authority.example',instanceId:'fixture-instance-123456',publicKeyPEM:generateKeyPairSync('ed25519').publicKey.export({type:'spki',format:'pem'})});
 try{
  writeFileSync(file,value,{mode:0o600});assert.equal(readAuthority(folder).origin,'https://authority.example');chmodSync(file,0o644);assert.throws(()=>readAuthority(folder));rmSync(file);
  writeFileSync(backup,value,{mode:0o600});symlinkSync(backup,file);assert.throws(()=>readAuthority(folder));rmSync(file);
  linkSync(backup,file);assert.throws(()=>readAuthority(folder));rmSync(file);
  mkdirSync(file);assert.throws(()=>readAuthority(folder));rmSync(file,{recursive:true});
  writeFileSync(file,' '.repeat(8193),{mode:0o600});assert.throws(()=>readAuthority(folder));
 }finally{rmSync(folder,{recursive:true,force:true})}
});

test('website gateway preserves central authority and has no local payment fallback',async()=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-gateway-')),seen=[];
 const upstream=http.createServer((req,res)=>{seen.push({path:req.url,authorization:req.headers.authorization,origin:req.headers.origin});res.setHeader('Content-Type','application/json');res.end(JSON.stringify({data:{central:true}}))});
 await new Promise(r=>upstream.listen(0,'127.0.0.1',r));
 const key=generateKeyPairSync('ed25519').publicKey.export({type:'spki',format:'pem'});
 writeFileSync(join(folder,'website-authority.json'),JSON.stringify({origin:`http://127.0.0.1:${upstream.address().port}`,publicKeyPEM:key,instanceId:'fixture-instance-123456',localTest:true}),{mode:0o600});
 const app=createWebsiteGateway({folder});await new Promise(r=>app.server.listen(0,'127.0.0.1',r));
 const base=`http://127.0.0.1:${app.server.address().port}`;
 try{
  const response=await fetch(base+'/api/device/config',{headers:{Authorization:'Bearer '+'a'.repeat(43)}});assert.equal(response.status,200);assert.equal((await response.json()).data.central,true);assert.equal(seen[0].path,'/api/client/device/config');assert.equal(seen[0].origin,undefined);
  const feedback=await fetch(base+'/api/device/line-feedback',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+'a'.repeat(43)},body:JSON.stringify({requestId:'fixture',sampleCount:3,switched:false})});assert.equal(feedback.status,200);assert.equal(seen.at(-1).path,'/api/client/device/line-feedback');assert.equal(seen.at(-1).origin,undefined);
  for(const [method,path] of [['GET','ai-accounts'],...['ai-accounts/launch','ai-accounts/login/start','ai-accounts/login/poll','ai-accounts/login/cancel','web-login','screening-reputation','network-status','coverage/status','coverage/enroll','coverage/pulse','coverage/stop'].map(p=>['POST',p])]){
   const r=await fetch(base+'/api/device/'+path,{method,headers:{Authorization:'Bearer '+'a'.repeat(43),...(method==='POST'?{'Content-Type':'application/json'}:{})},body:method==='POST'?JSON.stringify({requestId:'fixture'}):undefined});assert.equal(r.status,200);assert.equal(seen.at(-1).path,'/api/client/device/'+path);assert.equal(seen.at(-1).origin,undefined);
  }
  for(const path of ['coverage/status','coverage/enroll','coverage/pulse','coverage/stop']){
   const before=seen.length;
   assert.equal((await fetch(base+'/api/device/'+path)).status,404);
   assert.equal((await fetch(base+'/api/device/'+path,{method:'POST',headers:{Origin:'https://evil.example','Content-Type':'application/json'},body:'{}'})).status,403);
   assert.equal(seen.length,before);
  }
  assert.equal((await fetch(base+'/api/sandbox/pay',{method:'POST'})).status,404);
  assert.equal((await fetch(base+'/api/device/config',{headers:{Origin:'https://evil.example'}})).status,403);
  const badHost=await new Promise((resolve,reject)=>{http.get(base+'/api/device/config',{headers:{Host:'evil.example'}},r=>{r.resume();resolve(r.statusCode)}).on('error',reject)});assert.equal(badHost,403);
  assert.equal(existsSync(join(folder,'business.sqlite')),false);assert.equal(existsSync(join(folder,'secrets.json')),false);
  upstream.closeAllConnections();await new Promise(r=>upstream.close(r));
  const failed=await fetch(base+'/api/device/config');assert.equal(failed.status,503);assert.match((await failed.json()).error,/没有切换/);
 }finally{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));upstream.close();rmSync(folder,{recursive:true,force:true})}
});

test('bad authority config never silently becomes local sandbox',()=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-authority-'));try{
  for(const origin of ['http://example.com','https://example.com/path','https://user:pass@example.com','https://example.com/?key=bad']){
   writeFileSync(join(folder,'website-authority.json'),JSON.stringify({origin,instanceId:'fixture-instance-123456',publicKeyPEM:'bad'}),{mode:0o600});assert.throws(()=>readAuthority(folder));
  }
 }finally{rmSync(folder,{recursive:true,force:true})}
});

test('website redirects are rejected and bearer never follows to another host',async()=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-redirect-'));
 const key=generateKeyPairSync('ed25519').publicKey.export({type:'spki',format:'pem'});
 writeFileSync(join(folder,'website-authority.json'),JSON.stringify({origin:'https://authority.example',publicKeyPEM:key,instanceId:'fixture-instance-123456'}),{mode:0o600});
 let options;const app=createWebsiteGateway({folder,fetcher:async(url,init)=>{options=init;throw Error('redirect')}});await new Promise(r=>app.server.listen(0,'127.0.0.1',r));
 try{const response=await fetch(`http://127.0.0.1:${app.server.address().port}/api/device/config`);assert.equal(response.status,503);assert.equal(options.redirect,'error')}
 finally{app.server.closeAllConnections();await new Promise(r=>app.server.close(r));rmSync(folder,{recursive:true,force:true})}
});
