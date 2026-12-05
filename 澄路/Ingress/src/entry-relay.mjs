import net from 'node:net';
import {localForwardingLoop,localIPv4Addresses} from './forwarding-policy.mjs';

// L4 entry only. TLS, credentials, metering and revocation remain at ONE executor.
// Never interpret CONNECT, resolve client destinations or fall back to direct egress.
export function relayConfiguration(input,{ephemeral=false}={}) {
  const allowed=['host','port','backendIPv4','backendPort','maxConnections','connectTimeoutMs','prefaceTimeoutMs','idleTimeoutMs'];
  if(!input||typeof input!=='object'||Array.isArray(input)||Object.keys(input).some(k=>!allowed.includes(k)))throw Error('Invalid entry relay configuration');
  const c={host:'127.0.0.1',maxConnections:4096,connectTimeoutMs:5000,prefaceTimeoutMs:5000,idleTimeoutMs:120000,...input};
  const integer=(v,min,max)=>Number.isSafeInteger(v)&&v>=min&&v<=max;
  if(net.isIP(c.host)!==4||net.isIP(c.backendIPv4)!==4||!integer(c.port,ephemeral?0:1,65535)||!integer(c.backendPort,1,65535)||!integer(c.maxConnections,1,16384)||!integer(c.connectTimeoutMs,50,30000)||!integer(c.prefaceTimeoutMs,50,30000)||!integer(c.idleTimeoutMs,50,3600000))throw Error('Invalid entry relay limits or address');
  const first=Number(c.backendIPv4.split('.')[0]);
  if(first===0||first>=224)throw Error('Entry relay requires a fixed unicast backend');
  return Object.freeze(c);
}

export function createEntryRelay(input) {
  const config=relayConfiguration(input,{ephemeral:true}),sessions=new Set();
  let stopped=false;
  const server=net.createServer({allowHalfOpen:true},client=>{
    if(stopped||sessions.size>=config.maxConnections){client.destroy();return}
    const session={client,upstream:null};sessions.add(session);
    let preface=Buffer.alloc(0),accepted=false,connectTimer;
    const finish=()=>{clearTimeout(prefaceTimer);clearTimeout(connectTimer);client.destroy();session.upstream?.destroy();sessions.delete(session)};
    const prefaceTimer=setTimeout(finish,config.prefaceTimeoutMs);prefaceTimer.unref();
    session.finish=finish;client.on('error',finish);client.on('close',finish);client.setTimeout(config.idleTimeoutMs,finish);
    function firstData(chunk){
      // Inspect only the five-byte TLS record header; never log or retain payload.
      const needed=5-preface.length,take=Math.min(needed,chunk.length);
      preface=Buffer.concat([preface,chunk.subarray(0,take)]);
      if(preface.length<5)return;
      client.pause();client.off('data',firstData);clearTimeout(prefaceTimer);
      const length=preface.readUInt16BE(3);
      if(preface[0]!==22||preface[1]!==3||preface[2]>3||length<1||length>18432){finish();return}
      accepted=true;
      const upstream=net.connect({host:config.backendIPv4,port:config.backendPort,allowHalfOpen:true});session.upstream=upstream;
      upstream.on('error',finish);upstream.on('close',finish);upstream.setTimeout(config.idleTimeoutMs,finish);
      connectTimer=setTimeout(finish,config.connectTimeoutMs);connectTimer.unref();
      upstream.once('connect',()=>{
        clearTimeout(connectTimer);if(client.destroyed){finish();return}
        upstream.write(preface);preface=null;
        const rest=chunk.subarray(take);
        if(rest.length)upstream.write(rest);
        // pipe supplies bounded backpressure and propagates half-close in each direction.
        client.pipe(upstream);upstream.pipe(client);client.resume();
      });
    }
    client.on('data',firstData);
    client.on('end',()=>{if(!accepted)finish()});
  });
  // Avoid unhandled late listener errors. listen() still rejects its initial error.
  server.on('error',()=>{});
  return {server,config,
    get connections(){return sessions.size},
    async listen(){
      if(stopped||server.listening)throw Error('Entry relay cannot be started twice');
      const loops=port=>localForwardingLoop({destinationIPv4:config.backendIPv4,destinationPort:config.backendPort,host:config.host,port,localIPv4:localIPv4Addresses()});
      if(loops(config.port))throw Error('Entry relay cannot forward to itself');
      await new Promise((resolve,reject)=>{const error=e=>{server.off('listening',ready);reject(e)};const ready=()=>{server.off('error',error);resolve()};server.once('error',error);server.once('listening',ready);server.listen(config.port,config.host)});
      const address=server.address();
      if(loops(address.port)){
        await this.close();throw Error('Entry relay cannot forward to itself');
      }
      return address;
    },
    async close(){stopped=true;for(const session of sessions)session.finish();if(server.listening)await new Promise(resolve=>server.close(resolve))}
  };
}
