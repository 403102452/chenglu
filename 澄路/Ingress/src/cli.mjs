import {readFileSync,lstatSync,unlinkSync} from 'node:fs';
import {resolve,join} from 'node:path';
import {IngressStore} from './store.mjs';
import {createIngress} from './server.mjs';
import {control,listenControl} from './control.mjs';
import {privateFile,listenRemoteControl} from './remote-control.mjs';
import {createEntryRelay,relayConfiguration} from './entry-relay.mjs';

process.umask(0o077);
const [action,path,username]=process.argv.slice(2);
function json(file){if(lstatSync(file).size>65536)throw Error('Input file too large');return JSON.parse(readFileSync(file,'utf8'))}
function fixedUpstream(c){
  if(c===undefined)return null;
  try{
    if(!c||typeof c!=='object'||Array.isArray(c)||Object.keys(c).some(k=>!['host','port','servername','credentialsFile','caFile'].includes(k)))throw Error();
    const secret=JSON.parse(privateFile(c.credentialsFile,1024));
    if(!secret||Object.keys(secret).sort().join(',')!=='password,username')throw Error();
    return {host:c.host,port:c.port,servername:c.servername,...secret,...(c.caFile===undefined?{}:{ca:privateFile(c.caFile)})};
  }catch{throw Error('Invalid private upstream configuration')}
}
async function stdin(){let bytes=0,parts=[];for await(const part of process.stdin){bytes+=part.length;if(bytes>8192)throw Error('Input too large');parts.push(part)}return JSON.parse(Buffer.concat(parts))}
try{
  if(action==='relay'){
    let config;try{config=relayConfiguration(JSON.parse(privateFile(path,8192)))}catch{throw Error('Invalid private entry relay configuration')}
    const relay=createEntryRelay(config);
    await relay.listen();
    process.stdout.write(JSON.stringify({event:'entry-relay-listening',address:relay.server.address(),protocol:'end-to-end TLS passthrough',metering:'single backend executor'})+'\n');
    let closing=false;const stop=async()=>{if(closing)return;closing=true;await relay.close()};
    process.on('SIGTERM',()=>stop().catch(()=>process.exitCode=1));process.on('SIGINT',()=>stop().catch(()=>process.exitCode=1));
  }else if(action==='remote-control'){
    const remote=await listenRemoteControl(JSON.parse(privateFile(path,8192)));
    process.stdout.write(JSON.stringify({event:'remote-control-listening',address:remote.server.address(),authentication:'pinned-mutual-tls'})+'\n');
    let closing=false;const stop=async()=>{if(closing)return;closing=true;await remote.close()};
    process.on('SIGTERM',()=>stop().catch(()=>process.exitCode=1));process.on('SIGINT',()=>stop().catch(()=>process.exitCode=1));
  }else if(action==='serve'){
    const config=json(path);if(config.allowLoopbackTargets)throw Error('CLI does not enable test target exceptions');
    const folder=resolve(config.dataDirectory),store=new IngressStore(folder);
    const tls=config.tls?{cert:readFileSync(config.tls.cert),key:readFileSync(config.tls.key),minVersion:'TLSv1.2'}:undefined;
    const ingress=createIngress({store,host:config.host,port:config.port,egressIPv4:config.egressIPv4,tls,diagnostics:config.diagnostics??false,upstream:fixedUpstream(config.upstream)});let local;
    try{await ingress.listen();local=await listenControl(ingress)}catch(e){await ingress.close();store.close();throw e}
    process.stdout.write(JSON.stringify({event:'listening',address:ingress.server.address(),control:'owner-only Unix socket',protocol:'HTTP CONNECT TCP'})+'\n');
    let closing=false;const stop=async()=>{if(closing)return;closing=true;await local.close();await ingress.close();store.close()};
    process.on('SIGTERM',()=>stop().catch(()=>process.exitCode=1));process.on('SIGINT',()=>stop().catch(()=>process.exitCode=1));
  }else if(['put-user','disable','status'].includes(action)){
    const result=await control(resolve(path),action==='put-user'?{action,user:await stdin()}:{action,username});process.stdout.write(JSON.stringify(result,null,2)+'\n');
  }else if(action==='recover-lock'){
    const folder=resolve(path),lock=join(folder,'ingress.lock'),data=json(lock);
    if(!Number.isSafeInteger(data.pid)||data.pid<1)throw Error('Invalid lock; operator inspection required');
    let dead=false;try{process.kill(data.pid,0)}catch(e){if(e.code==='ESRCH')dead=true;else throw e}
    if(!dead)throw Error('Recorded process still exists; refusing lock recovery');
    const socket=join(folder,'control.sock');try{if(!lstatSync(socket).isSocket())throw Error('Unexpected control path');unlinkSync(socket)}catch(e){if(e.code!=='ENOENT')throw e}
    unlinkSync(lock);process.stdout.write('Recovered stale executor lock; no service started.\n');
  }else throw Error('Usage: cli.mjs serve CONFIG | relay CONFIG | remote-control CONFIG | put-user DATA_DIR < USER_JSON | disable DATA_DIR USER | status DATA_DIR USER | recover-lock DATA_DIR');
}catch(e){process.stderr.write(e.message+'\n');process.exitCode=1}
