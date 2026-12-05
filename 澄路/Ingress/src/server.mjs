import http from 'node:http';
import {createTargetDiagnostics} from './diagnostics.mjs';
import {createFixedUpstream} from './upstream.mjs';
import https from 'node:https';
import net from 'node:net';
import dns from 'node:dns/promises';
import {Transform} from 'node:stream';
import {openSync,writeFileSync,closeSync,unlinkSync} from 'node:fs';
import {join} from 'node:path';
import {setTimeout as delay} from 'node:timers/promises';
import {localForwardingLoop,localIPv4Addresses} from './forwarding-policy.mjs';

export function publicIPv4(ip){
  if(!net.isIPv4(ip))return false;const [a,b,c]=ip.split('.').map(Number);
  return a>0&&a<224&&![10,127].includes(a)&&!(a===100&&b>=64&&b<=127)&&!(a===169&&b===254)&&!(a===172&&b>=16&&b<=31)&&!(a===192&&[0,168].includes(b))&&!(a===198&&[18,19].includes(b))&&!(a===198&&b===51&&c===100)&&!(a===203&&b===0&&c===113);
}
function target(value){
  const m=/^([A-Za-z0-9.-]{1,253}):([0-9]{1,5})$/.exec(value||'');
  if(!m||!Number(m[2])||Number(m[2])>65535||m[1].split('.').some(s=>!s||s.length>63||!/^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$/.test(s)))throw Error('Invalid IPv4 target');
  return {host:m[1],port:Number(m[2])};
}
export function createIngress({store,host='127.0.0.1',port=0,tls,egressIPv4,allowLoopbackTargets=false,lookup=dns.lookup,handshakeTimeoutMs=10000,maintenanceMs=250,maxSockets=4096,diagnostics=false,diagnosticFixture=null,upstream:upstreamConfig=null}){
  if(!net.isIPv4(host)||!net.isIPv4(egressIPv4)||egressIPv4==='0.0.0.0')throw Error('Explicit IPv4 listener and egress binding required');
  if(!Number.isInteger(port)||port<0||port>65535)throw Error('Invalid listener port');
  if(tls&&(!tls.key||!tls.cert))throw Error('TLS certificate and key required');
  if(host!=='127.0.0.1'&&(!tls||allowLoopbackTargets))throw Error('Public ingress requires TLS and public targets');
  const upstreamLoops=p=>upstreamConfig&&localForwardingLoop({destinationIPv4:upstreamConfig.host,destinationPort:upstreamConfig.port,host,port:p,localIPv4:[egressIPv4,...localIPv4Addresses()]});
  if(upstreamLoops(port))throw Error('Fixed upstream cannot reference this executor');
  const lock=join(store.folder,'ingress.lock');let locked=false,stopping=false,authPending=0;
  const relay=upstreamConfig?createFixedUpstream({config:upstreamConfig,egressIPv4,publicIPv4,allowLoopback:allowLoopbackTargets&&host==='127.0.0.1',now:()=>store.now()}):null;
  const probe=createTargetDiagnostics({enabled:diagnostics,egressIPv4,publicIPv4,now:()=>store.now(),lookup,fixture:diagnosticFixture,upstream:relay});
  const sockets=new Set(),sessions=new Map(),lanes=new Map(),observations=new Map();
  const facts=username=>{if(!observations.has(username))observations.set(username,{accepted:0,targetConnectFailures:0,upstreamConnectFailures:0});return observations.get(username)};
  const server=(tls?https:http).createServer({...tls,allowHalfOpen:true,maxHeaderSize:4096,headersTimeout:5000,requestTimeout:5000},(_req,res)=>{res.writeHead(405,{'Connection':'close','Content-Length':'0'});res.end()});
  server.maxConnections=maxSockets;
  server.on('connection',socket=>{sockets.add(socket);socket.on('close',()=>sockets.delete(socket));socket.on('error',()=>{});socket.setTimeout(15000,()=>socket.destroy())});
  server.on('clientError',(_err,socket)=>socket.destroy());
  const members=username=>sessions.get(username)||new Set();
  function permitted(session){
    const u=store.get(session.username);if(!u||u.epoch!==session.epoch)return false;
    if(store.active(u))return true;
    return session.established&&u.policy.existingConnections==='grace'&&store.now()<store.stoppedAt(u)+u.policy.graceSeconds*1000;
  }
  function end(session){if(session.closed)return;session.closed=true;session.abort.abort();session.client.destroy();session.upstream?.destroy();for(const stream of session.streams)stream.destroy();const group=members(session.username);group.delete(session);if(!group.size){sessions.delete(session.username);lanes.delete(session.username)}}
  function reject(client,status){client.end(`HTTP/1.1 ${status} Denied\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);const timer=setTimeout(()=>client.destroy(),1000);timer.unref();client.once('close',()=>clearTimeout(timer))}
  async function meter(session,direction,buffer){
    // Shared per-user schedule across upload/download and all connections.
    for(let offset=0;offset<buffer.length;offset+=16384){
      const part=buffer.subarray(offset,offset+16384),u=store.get(session.username);
      if(session.closed||!permitted(session))throw Error('Access ended');
      if(u.policy.rateMbps!==null){
        const now=Date.now(),scheduled=Math.max(now,lanes.get(session.username)||0)+part.length*8/(u.policy.rateMbps*1000);
        lanes.set(session.username,scheduled);await delay(Math.ceil(scheduled-now),null,{signal:session.abort.signal});
      }
      if(session.closed||!permitted(session))throw Error('Access ended');
      if(!store.charge(session.username,direction,part.length,{epoch:session.epoch})){store.event(session.username,'quota-denied');for(const other of members(session.username))end(other);throw Error('Quota exceeded')}
      yieldPart(part);
    }
    function yieldPart(part){session.currentPush[direction](part)}
  }
  function metered(session,direction){
    const stream=new Transform({highWaterMark:16384,transform(chunk,_encoding,callback){session.currentPush[direction]=part=>this.push(part);meter(session,direction,chunk).then(()=>callback(),()=>callback(Error('Transfer stopped')))}});
    stream.on('error',()=>end(session));session.streams.push(stream);return stream;
  }
  server.on('connect',async(req,client,head)=>{
    client.pause();let session;
    try{
      if(stopping)return reject(client,503);
      if(authPending>=4)return reject(client,429);
      let u;authPending++;try{u=await store.authenticate(req.headers['proxy-authorization'])}finally{authPending--}
      if(client.destroyed)return;if(stopping)return reject(client,503);if(!u)return reject(client,407);
      const destination=target(req.url),group=members(u.username),usage=store.usage(u.username);
      if(u.policy.connections!==null&&group.size>=u.policy.connections)return reject(client,429);
      if(u.policy.monthlyBytes!==null&&u.policy.overage==='suspend'&&usage.uploadBytes+usage.downloadBytes>=u.policy.monthlyBytes)return reject(client,403);
      session={username:u.username,epoch:u.epoch,client,upstream:null,abort:new AbortController(),streams:[],currentPush:{},closed:false};group.add(session);sessions.set(u.username,group);
      client.once('close',()=>end(session));client.once('error',()=>end(session));
      const timeout=setTimeout(()=>{session.targetError=true;end(session)},handshakeTimeoutMs);timeout.unref();
      try{
        const addresses=net.isIPv4(destination.host)?[{address:destination.host}]:await lookup(destination.host,{family:4,all:true});
        const ip=addresses.find(a=>publicIPv4(a.address)||(allowLoopbackTargets&&a.address==='127.0.0.1'))?.address;
        if(!ip)throw Error('Target not public');if(session.closed||!permitted(session))throw Error('Access ended');
        const upstream=relay?await relay.open(ip,destination.port,{signal:session.abort.signal}):net.connect({host:ip,port:destination.port,family:4,localAddress:egressIPv4,allowHalfOpen:true});session.upstream=upstream;
        upstream.on('error',()=>{session.targetError=true;end(session)});upstream.on('close',()=>{if(!upstream.readableEnded)end(session)});
        if(!relay)await new Promise((resolve,reject)=>{upstream.once('connect',resolve);upstream.once('error',reject);upstream.once('close',()=>reject(Error('Closed')))});
        if(session.closed||!permitted(session))throw Error('Access ended');
        session.established=true;facts(u.username).accepted++;facts(u.username).lastAcceptedAt=store.now();store.event(u.username,'connected');client.setTimeout(0);upstream.setTimeout(0);
        const upload=metered(session,'upload'),download=metered(session,'download');
        client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        upload.pipe(upstream);upstream.pipe(download).pipe(client);
        if(head.length)upload.write(head);client.pipe(upload);client.resume();
      }finally{clearTimeout(timeout)}
    }catch(error){
      if(session){
        try{
          let kind='target-connect-failed';
          if(error.message==='Target not public')kind='target-policy-denied';
          else if(!session.targetError&&(session.closed||!permitted(session)))kind='access-ended';
          else if(error.code==='CHENGLU_FIXED_UPSTREAM')kind='upstream-connect-failed';
          if(kind==='target-connect-failed')facts(session.username).targetConnectFailures++;
          if(kind==='upstream-connect-failed')facts(session.username).upstreamConnectFailures++;
          store.event(session.username,kind);
        }catch{/* Storage failure must still close this connection. */}
        finally{end(session)}
      }else reject(client,400);
    }
  });
  let timer;
  function maintain(){
    try{for(const [username,group] of sessions){const state=store.status(username),limit=state?.policy.connections;let index=0;for(const session of [...group]){if(!permitted(session)||state?.accessState==='quota-exhausted'||(limit!==null&&limit!==undefined&&index++>=limit))end(session)}}}
    catch{for(const group of sessions.values())for(const session of group)end(session)}
  }
  return {server,store,
    async listen(){
      // A single executor owns a meter DB: per-user concurrency cannot be
      // bypassed by starting another listener with the same credentials/DB.
      const fd=openSync(lock,'wx',0o600);writeFileSync(fd,JSON.stringify({pid:process.pid}));closeSync(fd);locked=true;
      try{await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(port,host,resolve)});if(upstreamLoops(server.address().port))throw Error('Fixed upstream cannot reference this executor');timer=setInterval(maintain,maintenanceMs);timer.unref();probe.start();return server.address()}
      catch(e){if(server.listening)await new Promise(r=>server.close(r));unlinkSync(lock);locked=false;throw e}
    },
    status(username){const state=store.status(username),observed=facts(username);return state?{...state,connections:members(username).size,source:'ingress-authoritative',scope:'TCP admitted payload bytes, upload + download, UTC calendar month',listener:server.listening,egressIPv4,diagnostics:{clientEntry:{state:observed.accepted?'observed':'unknown',measuredAt:observed.lastAcceptedAt??null},entryExit:relay?relay.snapshot():{state:'same-host',measuredAt:store.now()},exitTarget:probe.snapshot()},counters:{...observed}}:null},
    maintain,
    async close(){stopping=true;clearInterval(timer);relay?.close();await probe.close();for(const group of sessions.values())for(const session of [...group])end(session);for(const s of sockets)s.destroy();if(server.listening)await new Promise(resolve=>server.close(resolve));if(locked){unlinkSync(lock);locked=false}},
  };
}
