import https from 'node:https';
import {openSync,closeSync,fstatSync,readFileSync,constants,lstatSync} from 'node:fs';
import {isAbsolute,join} from 'node:path';
import {isIP} from 'node:net';
import {control} from './control.mjs';

export function privateFile(path,max=65536){
 if(typeof path!=='string'||!isAbsolute(path))throw Error('Private file required');
 const fd=openSync(path,constants.O_RDONLY|constants.O_NOFOLLOW);
 try{const s=fstatSync(fd);if(!s.isFile()||s.uid!==process.geteuid()||(s.mode&0o077)||s.nlink!==1||s.size>max)throw Error('Unsafe private file');return readFileSync(fd)}finally{closeSync(fd)}
}
function localDirectory(directory,socket=false){
 if(typeof directory!=='string'||!isAbsolute(directory))throw Error('Private ingress directory required');
 const s=lstatSync(directory);if(!s.isDirectory()||s.uid!==process.geteuid()||(s.mode&0o077))throw Error('Unsafe ingress directory');
 if(socket){const f=lstatSync(join(directory,'control.sock'));if(!f.isSocket()||f.uid!==process.geteuid()||(f.mode&0o077))throw Error('Unsafe control socket')}
}
export function remoteConfiguration(v){
 const fields=['dataDirectory','host','port','tls','clientCertificateSHA256'];
 if(!v||typeof v!=='object'||Object.keys(v).length!==fields.length||fields.some(k=>!(k in v)))throw Error('Invalid remote configuration');
 if(isIP(v.host)!==4||!Number.isInteger(v.port)||v.port<0||v.port>65535||(v.port===0&&v.host!=='127.0.0.1'))throw Error('Invalid IPv4 listener');
 if(!v.tls||Object.keys(v.tls).sort().join(',')!=='ca,cert,key')throw Error('TLS files required');
 if(!Array.isArray(v.clientCertificateSHA256)||v.clientCertificateSHA256.length<1||v.clientCertificateSHA256.length>2||v.clientCertificateSHA256.some(p=>typeof p!=='string'||!/^[a-f0-9]{64}$/.test(p)))throw Error('Explicit controller certificate pins required');
 localDirectory(v.dataDirectory);
 const tls={ca:privateFile(v.tls.ca),cert:privateFile(v.tls.cert),key:privateFile(v.tls.key)};
 return {config:structuredClone(v),tls};
}
// Dedicated operator control plane. No tunnelling, shell, arbitrary path or URL.
// Operator certificate revocation requires stopping/restarting only this facade;
// close() destroys existing control connections, without stopping user traffic.
export async function listenRemoteControl(input){
 const {config:c,tls}=remoteConfiguration(input);let active=0;
 const server=https.createServer({...tls,minVersion:'TLSv1.2',ciphers:'TLS_AES_256_GCM_SHA384:TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-ECDSA-AES128-GCM-SHA256',requestCert:true,rejectUnauthorized:true,handshakeTimeout:5000,maxHeaderSize:2048,requestTimeout:5000,headersTimeout:5000},async(req,res)=>{
  res.setHeader('Content-Type','application/json');res.setHeader('Cache-Control','no-store');res.setHeader('Connection','close');
  const end=(status,error)=>{if(!res.destroyed){res.statusCode=status;res.end(JSON.stringify({error}))}};
  const fingerprint=req.socket.getPeerCertificate().fingerprint256?.replaceAll(':','').toLowerCase();
  if(!req.socket.authorized||!c.clientCertificateSHA256.includes(fingerprint)){end(403,'Controller rejected');return}
  if(req.method!=='POST'||req.url!=='/control'||req.headers.origin||req.headers['content-type']!=='application/json'||req.headers['content-encoding']){end(400,'Control request rejected');return}
  if(active>=8){end(503,'Control busy');return}
  active++;const deadline=setTimeout(()=>req.socket.destroy(),6000);deadline.unref();
  try{
   let size=0,parts=[];for await(const part of req){size+=part.length;if(size>8192)throw Error('size');parts.push(part)}
   const value=JSON.parse(Buffer.concat(parts));
   if(!value||typeof value!=='object'||Array.isArray(value))throw Error('shape');
   const fields=value.action==='put-user'?['action','user']:['action','username'];
   if(!['put-user','status','disable'].includes(value.action)||Object.keys(value).length!==fields.length||fields.some(k=>!(k in value)))throw Error('action');
   localDirectory(c.dataDirectory,true);
   const result=await control(c.dataDirectory,value);
   const output=JSON.stringify({data:result});if(Buffer.byteLength(output)>65536)throw Error('response');
   if(!res.destroyed)res.end(output);
  }catch(e){end(e.status===404?404:400,'Control operation rejected')}
  finally{clearTimeout(deadline);active--}
 });
 server.maxConnections=32;server.keepAliveTimeout=1;server.maxRequestsPerSocket=1;
 server.on('connect',(_req,socket)=>socket.destroy());server.on('upgrade',(_req,socket)=>socket.destroy());
 await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(c.port,c.host,resolve)});
 return {server,async close(){server.closeAllConnections();await new Promise(resolve=>server.close(resolve))}};
}
