import http from 'node:http';
import {chmodSync} from 'node:fs';
import {join} from 'node:path';

// No public admin listener: local operators / a future authenticated agent use
// an owner-only Unix socket. Credentials never appear in URLs or responses.
export async function listenControl(ingress){
  const path=join(ingress.store.folder,'control.sock');
  const server=http.createServer({maxHeaderSize:2048,requestTimeout:5000,headersTimeout:5000},async(req,res)=>{
    res.setHeader('Content-Type','application/json');res.setHeader('Cache-Control','no-store');res.setHeader('Connection','close');
    try{
      if(req.method!=='POST'||req.url!=='/control'||req.headers.origin||req.headers.host!=='localhost')throw Error('Invalid local control request');
      let size=0,parts=[];for await(const part of req){size+=part.length;if(size>8192)throw Error('Request too large');parts.push(part)}
      const input=JSON.parse(Buffer.concat(parts));if(!input||typeof input!=='object'||Array.isArray(input))throw Error('Invalid control input');
      if(input.action==='put-user')ingress.store.setUser(input.user);
      else if(input.action==='disable')ingress.store.disable(input.username);
      else if(input.action!=='status')throw Error('Unknown control action');
      ingress.maintain();const status=ingress.status(input.user?.username??input.username);
      if(!status){res.statusCode=404;res.end(JSON.stringify({error:'Unknown user'}));return;}res.end(JSON.stringify({data:status}));
    }catch{res.statusCode=400;res.end(JSON.stringify({error:'Control rejected; check user, policy and request format'}))}
  });
  await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(path,resolve)});
  try{chmodSync(path,0o600)}catch(e){await new Promise(resolve=>server.close(resolve));throw e}
  return {path,async close(){server.closeAllConnections();await new Promise(resolve=>server.close(resolve))}};
}

export async function control(folder,input){
  const data=Buffer.from(JSON.stringify(input));if(data.length>8192)throw Error('Control request too large');
  return new Promise((resolve,reject)=>{
    const req=http.request({socketPath:join(folder,'control.sock'),path:'/control',method:'POST',headers:{Host:'localhost','Content-Type':'application/json','Content-Length':data.length},agent:false},res=>{
      let size=0,parts=[];res.on('data',part=>{size+=part.length;if(size>65536){req.destroy(Error('Control response too large'));return}parts.push(part)});
      res.on('end',()=>{try{const value=JSON.parse(Buffer.concat(parts));if(res.statusCode!==200){const error=Error(value.error||'Control failed');error.status=res.statusCode;throw error;}resolve(value.data)}catch(e){reject(e)}});res.on('error',reject);
    });const deadline=setTimeout(()=>req.destroy(Error('Control deadline exceeded')),5000);deadline.unref();req.once('close',()=>clearTimeout(deadline));req.setTimeout(5000,()=>req.destroy(Error('Control timeout')));req.on('error',reject);req.end(data);
  });
}
