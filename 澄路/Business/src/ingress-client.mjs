import http from 'node:http';
import https from 'node:https';
import tls from 'node:tls';
import {join,isAbsolute} from 'node:path';
import {isIP} from 'node:net';
import {openSync,closeSync,fstatSync,readFileSync,constants} from 'node:fs';
function privateFile(path){
 if(typeof path!=='string'||!isAbsolute(path))throw Error('Private TLS file required');
 const fd=openSync(path,constants.O_RDONLY|constants.O_NOFOLLOW);
 try{const s=fstatSync(fd);if(!s.isFile()||s.uid!==process.geteuid()||(s.mode&0o077)||s.nlink!==1||s.size>65536)throw Error('Unsafe TLS file');return readFileSync(fd)}finally{closeSync(fd)}
}
export function remoteControlConfiguration(v){
 const fields=['transport','host','port','serverName','caFile','certFile','keyFile','serverCertificateSHA256'];
 if(!v||typeof v!=='object'||Object.keys(v).length!==fields.length||fields.some(k=>!(k in v))||v.transport!=='mtls')throw Error('Invalid remote control transport');
 if(isIP(v.host)!==4||v.host==='0.0.0.0'||Number(v.host.split('.')[0])>=224||!Number.isInteger(v.port)||v.port<1||v.port>65535)throw Error('Invalid control address');
 if(typeof v.serverName!=='string'||!/^[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?$/i.test(v.serverName)||typeof v.serverCertificateSHA256!=='string'||!/^[a-f0-9]{64}$/.test(v.serverCertificateSHA256))throw Error('Pinned TLS identity required');
 for(const k of ['caFile','certFile','keyFile'])privateFile(v[k]);return {...v};
}
// Fixed endpoint, one request, no redirects/fallback. Secret bodies never logged.
export function ingressControl(target,input) {
 const data=Buffer.from(JSON.stringify(input));if(data.length>8192)throw Error('Control request too large');
 let transport=http,options={socketPath:join(typeof target==='string'?target:'/', 'control.sock')},host='localhost';
 if(typeof target!=='string'){
  const c=remoteControlConfiguration(target);transport=https;host=c.serverName+':'+c.port;
  options={host:c.host,port:c.port,family:4,servername:isIP(c.serverName)?'':c.serverName,ca:privateFile(c.caFile),cert:privateFile(c.certFile),key:privateFile(c.keyFile),minVersion:'TLSv1.2',ciphers:'TLS_AES_256_GCM_SHA384:TLS_AES_128_GCM_SHA256:TLS_CHACHA20_POLY1305_SHA256:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-ECDSA-AES128-GCM-SHA256',rejectUnauthorized:true,
   checkServerIdentity:(_host,cert)=>tls.checkServerIdentity(c.serverName,cert)||(cert.fingerprint256?.replaceAll(':','').toLowerCase()===c.serverCertificateSHA256?undefined:Error('Pinned controller server rejected'))};
 }
 return new Promise((resolve,reject)=>{
  const req=transport.request({...options,path:'/control',method:'POST',headers:{Host:host,'Content-Type':'application/json','Content-Length':data.length,Connection:'close'},agent:false},res=>{
   let size=0,parts=[];
   res.on('data',part=>{size+=part.length;if(size>65536){req.destroy(Error('Control response too large'));return}parts.push(part)});
   res.on('end',()=>{try{const v=JSON.parse(Buffer.concat(parts));if(res.statusCode!==200){const e=Error('Ingress control rejected');e.status=res.statusCode;throw e}if(!v||typeof v.data!=='object'||v.data===null||Array.isArray(v.data))throw Error('Invalid control response');resolve(v.data)}catch{const e=Error('Ingress control rejected');e.status=res.statusCode;reject(e)}});
   res.on('error',()=>reject(Error('Control response failed')));
  });
  const deadline=setTimeout(()=>req.destroy(Error('Control deadline exceeded')),5000);deadline.unref();req.once('close',()=>clearTimeout(deadline));
  req.setTimeout(5000,()=>req.destroy(Error('Control timeout')));req.on('error',()=>reject(Error('Control transport failed')));req.end(data);
 });
}
