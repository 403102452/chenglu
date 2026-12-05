import http from 'node:http';
import https from 'node:https';
import tls from 'node:tls';
import {Fault} from './service.mjs';

export function validateProbeProxy(value){
 if(!value||Array.isArray(value)||Object.keys(value).some(k=>!['port','credential'].includes(k))||!Number.isInteger(value.port)||value.port<1024||value.port>65535||typeof value.credential!=='string'||!/^scan:[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(value.credential))throw new Fault(400,'探测通道参数无效');
 return {port:value.port,credential:value.credential};
}

// Factory arguments are process-owned test dependencies, never HTTP input.
// The production instance always checks the system trust store for IPQS.
export function createProbeIPQSFetcher({ca}={}){
 return async function fetchIPQS(url,options,rawProxy){
  const proxy=validateProbeProxy(rawProxy),target=new URL(url);
  if(target.origin!=='https://ipqualityscore.com'||target.username||target.password||target.hash||!/^\/api\/json\/ip\/[A-Za-z0-9_-]{12,256}\/(?:\d{1,3}\.){3}\d{1,3}$/.test(target.pathname)||target.search!=='?strictness=1&allow_public_access_points=true&lighter_penalties=true')throw new Fault(400,'信誉请求目标无效');
  const signal=options?.signal;
  if(signal?.aborted)throw new Error('probe cancelled');
  return await new Promise((resolve,reject)=>{
   const resources=new Set();let done=false,request;
   const agent=new https.Agent({keepAlive:false,maxSockets:1});
   function finish(error,value){
    if(done)return;done=true;signal?.removeEventListener('abort',abort);clearTimeout(timer);
    for(const resource of resources)resource.destroy();agent.destroy();
    if(error)reject(new Error('probe transport unavailable'));else resolve(value);
   }
   const abort=()=>finish(new Error('cancelled'));
   const timer=setTimeout(abort,5000);signal?.addEventListener('abort',abort,{once:true});
   agent.createConnection=(_options,callback)=>{
    let called=false;const ready=(error,socket)=>{if(called)return;called=true;callback(error,socket)};
    const tunnel=http.request({hostname:'127.0.0.1',port:proxy.port,method:'CONNECT',path:'ipqualityscore.com:443',agent:false,headers:{Host:'ipqualityscore.com:443','Proxy-Authorization':'Basic '+Buffer.from(proxy.credential).toString('base64')}});
    resources.add(tunnel);
    tunnel.once('error',()=>{ready(new Error('probe unavailable'));finish(new Error('probe unavailable'))});
    tunnel.once('connect',(response,socket,head)=>{
     resources.add(socket);
     if(done||response.statusCode!==200||head.length){ready(new Error('proxy rejected'));finish(new Error('proxy rejected'));return}
     const secured=tls.connect({socket,servername:'ipqualityscore.com',rejectUnauthorized:true,minVersion:'TLSv1.2',ALPNProtocols:['http/1.1'],...(ca?{ca}:{})});resources.add(secured);
     secured.once('error',()=>{ready(new Error('TLS rejected'));finish(new Error('TLS rejected'))});
     secured.once('secureConnect',()=>{if(done){secured.destroy();return}ready(null,secured)});
    });
    tunnel.end();
   };
   request=https.request(target,{agent,method:'GET',headers:{Accept:'application/json'}},response=>{
    resources.add(response);const chunks=[];let size=0;
    response.on('data',chunk=>{size+=chunk.length;if(size>32768){finish(new Error('response too large'));return}chunks.push(chunk)});
    response.once('error',()=>finish(new Error('response error')));
    response.once('end',()=>{
     // No redirect following; status is evaluated by Reputation.query.
     if((response.statusCode??0)<200||(response.statusCode??0)>599){finish(new Error('response status'));return}
     finish(null,new Response([204,205,304].includes(response.statusCode)?null:Buffer.concat(chunks),{status:response.statusCode,headers:{'Content-Type':'application/json'}}));
    });
   });resources.add(request);request.once('error',()=>finish(new Error('request failed')));request.end();
  });
 };
}
export const fetchIPQSviaProbe=createProbeIPQSFetcher();
