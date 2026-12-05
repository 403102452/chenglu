import {generateKeyPairSync,createPublicKey} from 'node:crypto';
import {mkdirSync,readFileSync,writeFileSync,existsSync,chmodSync,lstatSync} from 'node:fs';
import {resolve,dirname,join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {execFileSync} from 'node:child_process';
import {createPackage,verifyPackage,updateKeyID} from '../Business/src/update-package.mjs';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..'),keyDir=join(root,'.local-release'),privateFile=join(keyDir,'signing-key.pem'),publicFile=join(root,'Resources/update-public-key.b64');
const args=process.argv.slice(2);
function init(){
 if(!existsSync(keyDir))mkdirSync(keyDir,{mode:0o700});
 const st=lstatSync(keyDir);if(!st.isDirectory()||st.isSymbolicLink()||st.uid!==process.getuid())throw new Error('Release key directory ownership mismatch');chmodSync(keyDir,0o700);
 if(!existsSync(privateFile)){
  if(existsSync(publicFile))throw new Error('Public key exists but private key is missing; do not silently rotate the trusted key');
  const {privateKey}=generateKeyPairSync('ed25519');writeFileSync(privateFile,privateKey.export({format:'pem',type:'pkcs8'}),{mode:0o600,flag:'wx'});
 }
 const keyStat=lstatSync(privateFile);if(!keyStat.isFile()||keyStat.isSymbolicLink()||keyStat.nlink!==1||keyStat.uid!==process.getuid())throw new Error('Release signing key ownership mismatch');chmodSync(privateFile,0o600);
 const privateKey=readFileSync(privateFile),der=createPublicKey(privateKey).export({format:'der',type:'spki'}),raw=der.subarray(-32);
 if(existsSync(publicFile)){if(!Buffer.from(readFileSync(publicFile,'utf8').trim(),'base64').equals(raw))throw new Error('Pinned public key does not match signing key')}
 else writeFileSync(publicFile,raw.toString('base64')+'\n',{mode:0o644,flag:'wx'});
 return {privateKey,raw};
}
try{
 if(args.length===1&&args[0]==='init-key'){const {raw}=init();console.log('Local release key ready: '+updateKeyID(raw));}
 else if(args.length===3&&args[0]==='verify'){const raw=Buffer.from(readFileSync(resolve(args[2]),'utf8').trim(),'base64');const r=verifyPackage(resolve(args[1]),raw);console.log(JSON.stringify({bundleID:r.manifest.bundleID,version:r.manifest.version,build:r.manifest.build,size:r.size,sha256:r.sha256}));}
 else if(args.length>=3&&args.length<=4&&args[0]==='pack'){
  const {privateKey,raw}=init(),app=resolve(args[1]),output=resolve(args[2]);
  execFileSync('/usr/bin/codesign',['--verify','--deep','--strict',app],{stdio:'pipe'});
  const read=name=>execFileSync('/usr/libexec/PlistBuddy',['-c','Print :'+name,join(app,'Contents/Info.plist')],{encoding:'utf8'}).trim();
  const pinned=Buffer.from(readFileSync(join(app,'Contents/Resources/update-public-key.b64'),'utf8').trim(),'base64');if(!pinned.equals(raw))throw new Error('Application does not contain this release public key');
  const now=Math.floor(Date.now()/1000),metadata={bundleID:read('CFBundleIdentifier'),platform:'macos',architecture:'arm64',version:read('CFBundleShortVersionString'),build:Number(read('CFBundleVersion')),minimumOS:14,createdAt:now,expiresAt:now+30*86400,notes:args[3]?readFileSync(resolve(args[3]),'utf8'):'本机开发验证更新'};
  const r=createPackage(app,output,metadata,privateKey,raw);console.log(JSON.stringify({bundleID:metadata.bundleID,version:metadata.version,build:metadata.build,size:r.size,sha256:r.sha256}));
 }else{console.log('release.mjs init-key | pack <signed.app> <output.clupdate> [notes.txt] | verify <package.clupdate> <public-key.b64>');process.exitCode=2;}
}catch(error){console.error(error.message);process.exitCode=1}
