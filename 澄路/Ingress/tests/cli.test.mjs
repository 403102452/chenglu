import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn,execFileSync} from 'node:child_process';
import {once} from 'node:events';
import {mkdtempSync,writeFileSync,rmSync,existsSync,chmodSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import net from 'node:net';

test('operator CLI keeps credentials off argv, persists revocation and recovers only dead executor locks',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-ingress-cli-')),db=join(folder,'db'),config=join(folder,'config.json'),cli=fileURLToPath(new URL('../src/cli.mjs',import.meta.url));
 writeFileSync(config,JSON.stringify({dataDirectory:db,host:'127.0.0.1',port:0,egressIPv4:'127.0.0.1'}),{mode:0o600});const children=[];
 t.after(async()=>{for(const child of children)if(child.exitCode===null&&child.signalCode===null){child.kill('SIGKILL');await once(child,'exit')}rmSync(folder,{recursive:true,force:true})});
 async function start(){
  const child=spawn(process.execPath,[cli,'serve',config],{stdio:['ignore','pipe','pipe']});children.push(child);
  await new Promise((resolve,reject)=>{let output='';const timer=setTimeout(()=>reject(Error('CLI startup timed out')),4000);child.stdout.on('data',b=>{output+=b;if(output.includes('"event":"listening"')){clearTimeout(timer);resolve()}});child.once('exit',()=>{clearTimeout(timer);reject(Error('CLI exited before ready'))})});return child;
 }
 const command=(action,username,input)=>execFileSync(process.execPath,[cli,action,db,...(username?[username]:[])],{input:input?JSON.stringify(input):undefined,encoding:'utf8',timeout:4000,stdio:['pipe','pipe','pipe']});
 const first=await start();const result=JSON.parse(command('put-user',null,{username:'alice',password:'cli-synthetic-credential-123456',policy:{connections:2}}));assert(result.effective);assert(!JSON.stringify(result).includes('cli-synthetic-credential'));
 assert.throws(()=>command('recover-lock'),/still exists/);assert.equal(first.exitCode,null);
 const disabled=JSON.parse(command('disable','alice'));assert.equal(disabled.connections,0);assert.equal(disabled.effective,false);
 first.kill('SIGTERM');await once(first,'exit');assert.equal(first.exitCode,0);assert(!existsSync(join(db,'ingress.lock')));
 const second=await start();assert.equal(JSON.parse(command('status','alice')).effective,false);
 second.kill('SIGKILL');await once(second,'exit');assert(existsSync(join(db,'ingress.lock')));assert.match(command('recover-lock'),/Recovered/);
 const third=await start();assert.equal(JSON.parse(command('status','alice')).effective,false);third.kill('SIGTERM');await once(third,'exit');
});

test('upstream CLI loads owner-only credentials without exposing secrets or enabling test bypasses',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-upstream-cli-')),config=join(folder,'config.json'),secret=join(folder,'private.json'),cli=fileURLToPath(new URL('../src/cli.mjs',import.meta.url));
 const credential={username:'operator-fixture',password:'PRIVATE_FIXTURE_PASSWORD_123456789'};
 const base={dataDirectory:join(folder,'db'),host:'127.0.0.1',port:0,egressIPv4:'127.0.0.1',upstream:{host:'8.8.8.8',port:443,servername:'unused.example.test',credentialsFile:secret}};
 const children=[];t.after(async()=>{for(const c of children)if(c.exitCode===null&&c.signalCode===null){c.kill('SIGKILL');await once(c,'exit')}rmSync(folder,{recursive:true,force:true})});
 const run=async c=>{
  writeFileSync(config,JSON.stringify(c),{mode:0o600});const child=spawn(process.execPath,[cli,'serve',config],{stdio:['ignore','pipe','pipe']});children.push(child);let out='',err='';child.stdout.on('data',v=>out+=v);child.stderr.on('data',v=>err+=v);
  await new Promise((resolve,reject)=>{const timer=setTimeout(()=>{child.kill('SIGKILL');reject(Error('Fixture startup deadline'))},3000);child.once('exit',()=>{clearTimeout(timer);resolve()});child.stdout.on('data',()=>{if(out.includes('"event":"listening"'))child.kill('SIGTERM')})});
  assert(!out.includes(credential.password));assert(!err.includes(credential.password));return {code:child.exitCode,out,err};
 };
 writeFileSync(secret,JSON.stringify(credential),{mode:0o600});
 // No probe or client connection: the public placeholder is never contacted.
 assert.equal((await run(base)).code,0);
 chmodSync(secret,0o644);assert.equal((await run(base)).code,1);chmodSync(secret,0o600);
 writeFileSync(secret,'{"password":"'+credential.password+'" INVALID');assert.equal((await run(base)).code,1);writeFileSync(secret,JSON.stringify(credential));
 for(const changes of [{host:'127.0.0.1'},{host:'::1'},{password:credential.password},{allowLoopback:true},{rejectUnauthorized:false}])assert.equal((await run({...base,upstream:{...base.upstream,...changes}})).code,1);
});

test('entry relay CLI uses private config and shuts down its listener without touching authority data',async t=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-entry-cli-')),config=join(folder,'relay.json'),cli=fileURLToPath(new URL('../src/cli.mjs',import.meta.url));
 const reserve=net.createServer();await new Promise(r=>reserve.listen(0,'127.0.0.1',r));const port=reserve.address().port;await new Promise(r=>reserve.close(r));
 const base={host:'127.0.0.1',port,backendIPv4:'127.0.0.1',backendPort:port===65535?65534:65535},children=[];
 t.after(async()=>{for(const c of children)if(c.exitCode===null&&c.signalCode===null){c.kill('SIGKILL');await once(c,'exit')}rmSync(folder,{recursive:true,force:true})});
 async function run(c,mode=0o600){
  writeFileSync(config,JSON.stringify(c),{mode:0o600});chmodSync(config,mode);
  const child=spawn(process.execPath,[cli,'relay',config],{stdio:['ignore','pipe','pipe']});children.push(child);let out='',err='';child.stdout.on('data',v=>out+=v);child.stderr.on('data',v=>err+=v);
  await new Promise((r,j)=>{const timer=setTimeout(()=>{child.kill('SIGKILL');j(Error('Relay CLI deadline'))},3000);child.once('exit',()=>{clearTimeout(timer);r()});child.stdout.on('data',()=>{if(out.includes('entry-relay-listening'))child.kill('SIGTERM')})});return {code:child.exitCode,out,err};
 }
 const good=await run(base);assert.equal(good.code,0);assert.match(good.out,/end-to-end TLS passthrough/);assert(!existsSync(join(folder,'db')));
 assert.equal((await run(base,0o644)).code,1);
 for(const changes of [{port:0},{backendIPv4:'backend.example.test'},{directFallback:true},{tls:{rejectUnauthorized:false}}])assert.equal((await run({...base,...changes})).code,1);
});
