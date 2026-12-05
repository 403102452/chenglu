import https from 'node:https';
import {isIPv4} from 'node:net';

// Operator-owned, fixed TLS proxy. No URL, PAC, redirect, remote DNS or fallback.
export function createFixedUpstream({config:c,egressIPv4,publicIPv4,allowLoopback=false,now=Date.now,timeoutMs=8000}) {
 const fields=['host','port','servername','username','password','ca'];
 const valid=c&&typeof c==='object'&&!Array.isArray(c)&&Object.keys(c).every(k=>fields.includes(k))&&
   isIPv4(c.host)&&(publicIPv4(c.host)||(allowLoopback&&c.host==='127.0.0.1'))&&Number.isInteger(c.port)&&c.port>0&&c.port<=65535&&
   typeof c.servername==='string'&&!isIPv4(c.servername)&&c.servername.length<=253&&c.servername.includes('.')&&c.servername.split('.').every(s=>/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/.test(s))&&
   typeof c.username==='string'&&/^[\x21-\x39\x3b-\x7e]{1,128}$/.test(c.username)&&typeof c.password==='string'&&/^[\x21-\x7e]{1,256}$/.test(c.password)&&
   (c.ca===undefined||typeof c.ca==='string'||Buffer.isBuffer(c.ca));
 if(!valid||!isIPv4(egressIPv4)||egressIPv4==='0.0.0.0')throw Error('Invalid fixed TLS upstream');
 const endpoint={host:c.host,port:c.port,servername:c.servername,username:c.username,password:c.password,...(c.ca===undefined?{}:{ca:c.ca})};
 const pending=new Set();let closed=false,value={state:'unknown',measuredAt:null};
 function open(ip,port,{signal,deadlineMs=timeoutMs}={}){
  if(closed||signal?.aborted)return Promise.reject(Error('Upstream cancelled'));
    if(ip===endpoint.host&&port===endpoint.port)return Promise.reject(Error('Upstream cannot tunnel to itself'));
  if(!isIPv4(ip)||!(publicIPv4(ip)||(allowLoopback&&ip==='127.0.0.1'))||!Number.isInteger(port)||port<1||port>65535||!Number.isInteger(deadlineMs)||deadlineMs<1||deadlineMs>timeoutMs)return Promise.reject(Error('Upstream target rejected'));
  return new Promise((resolve,reject)=>{
   let request,done=false,connected=false,secure=false;
   const clear=()=>{clearTimeout(deadline);pending.delete(cancel);signal?.removeEventListener('abort',cancel)};
   const fail=(state,record=true)=>{if(done)return;done=true;clear();request?.destroy();if(record&&!closed)value={state,measuredAt:now()};reject(Object.assign(Error('Fixed upstream unavailable'),{code:'CHENGLU_FIXED_UPSTREAM'}))};
   const cancel=()=>fail('unknown',false);pending.add(cancel);signal?.addEventListener('abort',cancel,{once:true});
   const deadline=setTimeout(()=>fail('upstream-timeout'),deadlineMs);deadline.unref();
   try{
    const authority=ip+':'+port;
    request=https.request({hostname:endpoint.host,port:endpoint.port,servername:endpoint.servername,localAddress:egressIPv4,family:4,
     method:'CONNECT',path:authority,agent:false,minVersion:'TLSv1.2',rejectUnauthorized:true,maxHeaderSize:4096,
     ...(endpoint.ca===undefined?{}:{ca:endpoint.ca}),headers:{Host:authority,'Proxy-Authorization':'Basic '+Buffer.from(endpoint.username+':'+endpoint.password).toString('base64')} });
    request.on('socket',socket=>{socket.once('connect',()=>connected=true);socket.once('secureConnect',()=>secure=true)});
    request.once('connect',(response,socket,head)=>{
     socket.on('error',()=>{});socket.pause();
     if(done){socket.destroy();return}
     if(response.statusCode!==200||head.length>65536){socket.destroy();fail('upstream-denied');return}
     done=true;clear();value={state:'upstream-connected',measuredAt:now()};
     if(head.length)socket.unshift(head);resolve(socket);
    });
    request.once('response',response=>{response.destroy();fail('upstream-denied')});
    request.once('error',()=>fail(secure?'upstream-denied':connected?'upstream-tls-failed':'upstream-connect-failed'));
    request.end();
   }catch{fail('upstream-connect-failed')}
  });
 }
 return {open,snapshot:()=>({...value}),close(){closed=true;for(const cancel of [...pending])cancel()}};
}
