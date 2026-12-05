import https from 'node:https';
import net from 'node:net';
import {readFileSync,mkdirSync} from 'node:fs';
import {join} from 'node:path';
import {certificates} from './certificates.mjs';

// Real TLS CONNECT fixture. Only explicitly registered loopback ports can pass.
export async function fixedUpstreamFixture(folder){
 const certFolder=join(folder,'upstream-certs');mkdirSync(certFolder,{mode:0o700});
 const keys=certificates(certFolder),ca=readFileSync(keys.file('ca.pem')),sockets=new Set(),targets=new Set(),requests=[];
 const username='upstream-fixture',password='private-upstream-fixture-credential';let code=200,hold=false;const waiting=[];
 const tls={key:readFileSync(keys.file('server.key')),cert:readFileSync(keys.file('server.pem'))};
 const server=https.createServer(tls,(_req,res)=>{res.writeHead(405);res.end()});
 const remember=socket=>{sockets.add(socket);socket.on('error',()=>{});socket.once('close',()=>sockets.delete(socket))};
 server.on('connection',remember);server.on('tlsClientError',()=>{});
 server.on('connect',(req,client,head)=>{
  remember(client);client.pause();const authMatches=req.headers['proxy-authorization']==='Basic '+Buffer.from(username+':'+password).toString('base64');requests.push({authority:req.url,authMatches});
  const reply=()=>{
   if(client.destroyed)return;
   if(code!==200){client.end('HTTP/1.1 '+code+' Rejected\r\nLocation: https://must-not-follow.invalid/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');return}
   const m=/^127\.0\.0\.1:([0-9]+)$/.exec(req.url);
   if(!m||!targets.has(Number(m[1]))||!authMatches){client.destroy();return}
   const remote=net.connect({host:'127.0.0.1',port:Number(m[1]),allowHalfOpen:true});remember(remote);
   client.on('error',()=>remote.destroy());client.on('close',()=>remote.destroy());remote.on('error',()=>client.destroy());remote.on('close',()=>client.destroy());
   remote.once('connect',()=>{if(client.destroyed){remote.destroy();return}client.write('HTTP/1.1 200 Connection Established\r\n\r\n');if(head.length)remote.write(head);client.pipe(remote);remote.pipe(client);client.resume()});
  };
  if(hold){client.once('end',()=>client.destroy());client.resume();waiting.push(reply)}else reply();
 });
 await new Promise(r=>server.listen(0,'127.0.0.1',r));
 return {server,requests,targets,ca,tls,config:{host:'127.0.0.1',port:server.address().port,servername:'ingress.test',username,password,ca},
  set(status,paused=false){code=status;hold=paused},release(){for(const reply of waiting.splice(0))reply()},
  disconnect(){for(const socket of [...sockets])socket.destroy()},
  async close(){for(const socket of [...sockets])socket.destroy();await new Promise(r=>server.close(r))}};
}
