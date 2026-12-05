import test from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync} from 'node:crypto';
import {mkdtempSync,mkdirSync,writeFileSync,readFileSync,rmSync,cpSync,readdirSync,existsSync,chmodSync,symlinkSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,dirname,resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawn,spawnSync} from 'node:child_process';
import {createPackage} from '../Business/src/update-package.mjs';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..');
function command(executable,args){const r=spawnSync(executable,args,{encoding:'utf8'});assert.equal(r.status,0,r.stderr);return r.stdout}
function setup(t){
 const dir=mkdtempSync(join(tmpdir(),'chenglu-transaction-'));chmodSync(dir,0o700);t.after(()=>rmSync(dir,{recursive:true,force:true}));
 const pair=generateKeyPairSync('ed25519'),raw=pair.publicKey.export({format:'der',type:'spki'}).subarray(-32),key=join(dir,'key.b64');writeFileSync(key,raw.toString('base64'));
 const source=join(dir,'fixture.c'),binary=join(dir,'fixture');writeFileSync(source,'int main(void){return 0;}\n');command('/usr/bin/clang',[source,'-o',binary]);
 const target=join(dir,'Client.app');
 function bundle(app,build,version){
  for(const path of ['Contents/MacOS/Chenglu','Contents/MacOS/ChengluCLI','Contents/MacOS/ChengluUpdater','Contents/MacOS/ChengluHelper','Contents/Resources/node','Contents/Resources/mihomo']){mkdirSync(dirname(join(app,path)),{recursive:true,mode:0o755});cpSync(binary,join(app,path));chmodSync(join(app,path),0o755)}
  cpSync(join(root,'.build/ChengluUpdater-fixture'),join(app,'Contents/MacOS/ChengluUpdater'));
  writeFileSync(join(app,'Contents/Info.plist'),`<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.fengyu.chenglu.qa</string><key>CFBundleExecutable</key><string>Chenglu</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>${build}</string><key>CFBundleShortVersionString</key><string>${version}</string></dict></plist>`);
  writeFileSync(join(app,'Contents/Resources/update-public-key.b64'),raw.toString('base64'));writeFileSync(join(app,'Contents/Resources/fixture.txt'),'build '+build);
  command('/usr/bin/codesign',['--force','--deep','--sign','-',app]);command('/usr/bin/codesign',['--verify','--deep','--strict',app]);
 }
 bundle(target,2,'0.2.0');
 function pack(build=3,version='0.2.1',mutate,metadata={}){const app=join(dir,'Source-'+build+'.app');bundle(app,build,version);if(mutate)mutate(app);const now=Date.now()/1000,file=join(dir,'package-'+build+'.clupdate');createPackage(app,file,{bundleID:'com.fengyu.chenglu.qa',platform:'macos',architecture:'arm64',version,build,minimumOS:14,createdAt:now,expiresAt:now+86400,notes:'Signed minimal Mach-O fixture; never launched',...metadata},pair.privateKey,raw);return file}
 function run(operation,{package:file,crash}={}){return spawnSync(join(root,'.build/update-transaction-probe'),[operation,target,key,...(file?[file]:[])],{encoding:'utf8',env:{...process.env,...(crash?{CHENGLU_TEST_CRASH_STEP:crash}:{})}})}
 function ok(operation,options){const r=run(operation,options);assert.equal(r.status,0,r.stderr);return JSON.parse(r.stdout)}
 function area(){return join(dir,readdirSync(dir).find(x=>x.startsWith('.chenglu-update-')))}
 function build(){return Number(command('/usr/libexec/PlistBuddy',['-c','Print :CFBundleVersion',join(target,'Contents/Info.plist')]).trim())}
 return {dir,target,key,pack,run,ok,area,build};
}
test('signed replacement, explicit startup confirmation, rollback and cleanup form a closed transaction',t=>{
 const s=setup(t),file=s.pack();assert.equal(s.ok('prepare',{package:file}).phase,'prepared');assert.equal(s.build(),2);
 assert.equal(s.ok('install').phase,'installed');assert.equal(s.build(),3);assert.equal(s.ok('confirm').phase,'confirmed');assert.equal(s.ok('floor'),3);
 assert.equal(s.ok('rollback').phase,'rolledBack');assert.equal(s.build(),2);assert.equal(s.ok('floor'),3);
 assert(existsSync(join(s.area(),'failed.app')));s.ok('discard');assert(!existsSync(join(s.area(),'failed.app')));
 assert.equal(s.ok('prepare',{package:s.pack(4,'0.2.2')}).phase,'prepared');s.ok('discard');assert.equal(s.build(),2);
});
test('staging crashes preserve the old app and can be recovered or cancelled',async t=>{
 for(const step of ['preparing','stageMoved','prepared'])await t.test(step,t=>{const s=setup(t);assert.equal(s.run('prepare',{package:s.pack(),crash:step}).status,77);const state=s.ok('recover');assert.equal(state.phase,'prepared');assert.equal(s.build(),2);s.ok('discard')});
});
test('every interrupted replacement restores the exact old application without launch confirmation',async t=>{
 for(const step of ['installing','oldMoved','newMoved','installed'])await t.test(step,t=>{const s=setup(t);s.ok('prepare',{package:s.pack()});assert.equal(s.run('install',{crash:step}).status,77);assert.equal(s.ok('recover').phase,'rolledBack');assert.equal(s.build(),2);assert.equal(s.ok('recover').phase,'rolledBack');s.ok('discard');assert.equal(s.ok('floor'),0)});
});
test('rollback remains recoverable at each rename boundary and keeps the accepted build floor',async t=>{
 for(const step of ['rollbackPending','failedMoved','previousRestored'])await t.test(step,t=>{const s=setup(t);s.ok('prepare',{package:s.pack()});s.ok('install');s.ok('confirm');assert.equal(s.run('rollback',{crash:step}).status,77);assert.equal(s.ok('recover').phase,'rolledBack');assert.equal(s.build(),2);assert.equal(s.ok('floor'),3);s.ok('discard')});
});
test('changed staging files and changed backups are never installed or restored',t=>{
 const s=setup(t);s.ok('prepare',{package:s.pack()});const path='Contents/Resources/fixture.txt';writeFileSync(join(s.area(),'staged.app',path),'tampered');assert.notEqual(s.run('install').status,0);assert.equal(s.build(),2);
 const second=setup(t);second.ok('prepare',{package:second.pack()});second.ok('install');writeFileSync(join(second.area(),'previous.app',path),'tampered');assert.notEqual(second.run('rollback').status,0);assert.equal(second.build(),3);
});
test('modified target is preserved instead of being overwritten during recovery',t=>{
 const s=setup(t);s.ok('prepare',{package:s.pack()});s.ok('install');const file=join(s.target,'Contents/Resources/fixture.txt');writeFileSync(file,'user change');assert.notEqual(s.run('recover').status,0);assert.equal(readFileSync(file,'utf8'),'user change');assert(existsSync(join(s.area(),'previous.app')));
});
test('valid publisher signature cannot substitute for valid application code signature or matching metadata',t=>{
 const s=setup(t);const file=s.pack(3,'0.2.1',app=>writeFileSync(join(app,'Contents/Resources/fixture.txt'),'after codesign'));assert.notEqual(s.run('prepare',{package:file}).status,0);assert.equal(s.build(),2);
 const second=setup(t),mismatch=second.pack(3,'0.2.1',undefined,{build:4});assert.notEqual(second.run('prepare',{package:mismatch}).status,0);assert.equal(second.build(),2);
});
test('current-user directory ownership, symlink targets and unrelated recovery journals are rejected',t=>{
 const s=setup(t),file=s.pack();chmodSync(s.dir,0o777);assert.notEqual(s.run('prepare',{package:file}).status,0);chmodSync(s.dir,0o700);s.ok('prepare',{package:file});
 const journal=join(s.area(),'receipt.json'),value=JSON.parse(readFileSync(journal));value.target='/tmp/unrelated.app';writeFileSync(journal,JSON.stringify(value));assert.notEqual(s.run('install').status,0);assert.equal(s.build(),2);
 const other=setup(t),original=join(other.dir,'Original.app');cpSync(other.target,original,{recursive:true});rmSync(other.target,{recursive:true});symlinkSync(original,other.target);assert.notEqual(other.run('prepare',{package:other.pack()}).status,0);
});
test('accepted build floor survives rollback and refuses an intermediate signed downgrade',t=>{
 const s=setup(t);s.ok('prepare',{package:s.pack(5,'0.2.3')});s.ok('install');s.ok('confirm');s.ok('rollback');s.ok('discard');assert.equal(s.build(),2);assert.equal(s.ok('floor'),5);
 assert.notEqual(s.run('prepare',{package:s.pack(3,'0.2.1')}).status,0);assert.equal(s.build(),2);
});
test('isolated updater restores the old app when its newly launched child exits without acknowledging',t=>{
 const s=setup(t);s.ok('prepare',{package:s.pack()});const run=spawnSync(join(s.target,'Contents/MacOS/ChengluUpdater'),['install',s.target],{encoding:'utf8',timeout:20000});
 assert.equal(run.status,1,run.stderr);assert.equal(s.build(),2);assert.equal(s.ok('status').phase,'rolledBack');assert.equal(s.ok('floor'),0);
});
test('isolated recovery helper restores the original path after interruption between the two renames',t=>{
 const s=setup(t);s.ok('prepare',{package:s.pack()});assert.equal(s.run('install',{crash:'oldMoved'}).status,77);assert(!existsSync(s.target));
 const helper=join(s.area(),'previous.app/Contents/MacOS/ChengluUpdater'),run=spawnSync(helper,['recover',s.target],{encoding:'utf8',timeout:20000});
 assert.equal(run.status,0,run.stderr);assert.equal(s.build(),2);assert.equal(s.ok('status').phase,'rolledBack');
});
test('isolated updater accepts an acknowledgement only from its new child and confirms before child exits',async t=>{
 const s=setup(t),file=s.pack(3,'0.2.1',app=>{cpSync(join(root,'.build/update-app-fixture'),join(app,'Contents/MacOS/Chenglu'));command('/usr/bin/codesign',['--force','--deep','--sign','-',app])});
 s.ok('prepare',{package:file});const run=spawnSync(join(s.target,'Contents/MacOS/ChengluUpdater'),['install',s.target],{encoding:'utf8',timeout:20000});
 assert.equal(run.status,0,run.stderr);assert.equal(s.build(),3);assert.equal(s.ok('status').phase,'confirmed');assert.equal(s.ok('floor'),3);
 const ack=JSON.parse(readFileSync(join(s.area(),readdirSync(s.area()).find(x=>x.startsWith('ack-')))));
 for(let i=0;i<40;i++){const p=spawnSync('/bin/ps',['-p',ack.pid,'-o','comm='],{encoding:'utf8'});if(p.status!==0||!p.stdout.includes('Chenglu'))return;await new Promise(r=>setTimeout(r,50))}
 assert.fail('isolated acknowledgement fixture did not exit');
});

async function holdFixtureLock(t,path,seconds){
 const child=spawn('/usr/bin/python3',['-c','import fcntl,os,sys,time; fd=os.open(sys.argv[1],os.O_RDWR|os.O_CREAT,0o600); fcntl.flock(fd,fcntl.LOCK_EX); print("locked",flush=True); time.sleep(float(sys.argv[2])); os.close(fd)',path,String(seconds)],{stdio:['ignore','pipe','pipe']});
 t.after(()=>{if(child.exitCode===null)child.kill()});
 await new Promise((resolve,reject)=>{const timer=setTimeout(()=>reject(Error('lock fixture startup timed out')),5000);child.once('error',error=>{clearTimeout(timer);reject(error)});child.stdout.once('data',data=>{clearTimeout(timer);assert.match(String(data),/locked/);resolve()});child.once('exit',code=>{clearTimeout(timer);if(code!==0)reject(Error('lock fixture exited'))})});return child;
}
test('brief real lock contention waits then reads the unchanged transaction',async t=>{
 const s=setup(t);s.ok('prepare',{package:s.pack()});await holdFixtureLock(t,join(s.area(),'lock'),0.4);
 const before=Date.now(),state=s.ok('status');assert.equal(state.phase,'prepared');assert(Date.now()-before>=200);assert.equal(s.build(),2);
});
test('persistent lock contention times out without installing or removing the lock',async t=>{
 const s=setup(t);s.ok('prepare',{package:s.pack()});const path=join(s.area(),'lock');await holdFixtureLock(t,path,8);
 const before=Date.now(),result=s.run('install');assert.notEqual(result.status,0);assert.match(result.stderr,/更新锁/);assert(Date.now()-before>=1800);assert(Date.now()-before<7000);assert.equal(s.build(),2);assert(existsSync(path));
});

test('release updater retains real installed-guard protection independently of transaction fixtures',t=>{
 const s=setup(t),installed=existsSync('/Library/LaunchDaemons/com.fengyu.chenglu.daemon.plist');
 cpSync(join(root,'.build/ChengluUpdater'),join(s.target,'Contents/MacOS/ChengluUpdater'));command('/usr/bin/codesign',['--force','--deep','--sign','-',s.target]);
 s.ok('prepare',{package:s.pack()});const run=spawnSync(join(s.target,'Contents/MacOS/ChengluUpdater'),['install',s.target],{encoding:'utf8',timeout:20000});
 assert.equal(run.status,1);assert.equal(s.build(),2);
 if(installed){assert.match(run.stderr,/卸载网络防护后台/);assert.equal(s.ok('status').phase,'prepared')}else{assert.equal(s.ok('status').phase,'rolledBack')}
});
