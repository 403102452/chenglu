import https from 'node:https';
import dns from 'node:dns/promises';
import {isIPv4} from 'node:net';
import tls from 'node:tls';

// Executor-wide synthetic HEAD, never user traffic, mail, cookies or tokens.
// CLI accepts only an enable flag: neither customers nor control RPCs choose a URL.
export function createTargetDiagnostics({enabled=false,egressIPv4,publicIPv4,now=Date.now,lookup=dns.lookup,fixture=null,upstream=null}) {
  if(typeof enabled!=='boolean')throw Error('Diagnostic enable flag must be boolean');
  if(fixture&&(!fixture.ca||!Number.isInteger(fixture.port)||fixture.port<1||fixture.port>65535||egressIPv4!=='127.0.0.1'))throw Error('Invalid isolated diagnostic fixture');
  let value={state:'unknown',measuredAt:null},running=null,request=null,timer=null,closed=false,stopRun=null;
  const duration=fixture?.timeoutMs??4000;
  function run(){
    if(!enabled||closed)return Promise.resolve();if(running)return running;
    running=new Promise(resolve=>{
      let done=false,connected=false,secure=false,tunnel=null,agent=null;const abort=new AbortController();
      const finish=(state,httpStatus)=>{if(done)return;done=true;clearTimeout(deadline);abort.abort();request?.destroy();request=null;agent?.destroy();tunnel?.destroy();stopRun=null;if(!closed)value={state,measuredAt:now(),...(httpStatus?{httpStatus}:{})};resolve()};
      const deadline=setTimeout(()=>finish('timeout'),duration);deadline.unref();
      stopRun=()=>finish('unknown');
      (async()=>{
        let addresses;
        try{addresses=fixture?[{address:'127.0.0.1'}]:await lookup('claude.ai',{family:4,all:true})}
        catch{finish('dns-failed');return}
        if(done||closed)return;
        const address=addresses.find(a=>isIPv4(a.address)&&(fixture?a.address==='127.0.0.1':publicIPv4(a.address)))?.address;
        if(!address){finish('dns-failed');return}
        if(upstream){
          try{tunnel=await upstream.open(address,fixture?.port??443,{signal:abort.signal,deadlineMs:Math.max(1,duration-100)})}
          catch{finish('upstream-unavailable');return}
          if(done||closed){tunnel.destroy();return}
          connected=true;agent=new https.Agent({keepAlive:false});
          agent.createConnection=()=>tls.connect({socket:tunnel,servername:fixture?'ingress.test':'claude.ai',minVersion:'TLSv1.2',rejectUnauthorized:true,...(fixture?{ca:fixture.ca}:{})});
        }
        try{
          request=https.request({hostname:address,port:fixture?.port??443,servername:fixture?'ingress.test':'claude.ai',localAddress:egressIPv4,family:4,
            method:'HEAD',path:'/login',agent:agent??false,minVersion:'TLSv1.2',rejectUnauthorized:true,maxHeaderSize:4096,
            ...(fixture?{ca:fixture.ca}:{}),headers:{Host:fixture?'ingress.test':'claude.ai','User-Agent':'Chenglu-Diagnostics/1','Connection':'close'}},response=>{
              const code=response.statusCode;
              // Redirects prove only an HTTP response. Never follow Location.
              finish([401,403,429].includes(code)?'http-denied':code>=200&&code<400?'http-response':'http-error',code);
            });
          request.once('socket',socket=>{socket.once('connect',()=>{connected=true});socket.once('secureConnect',()=>{secure=true})});
          request.once('error',()=>finish(secure?'http-failed':connected?'tls-failed':'connect-failed'));request.end();
        }catch{finish('connect-failed')}
      })().catch(()=>finish('http-failed'));
    }).finally(()=>{running=null});return running;
  }
  return {
    snapshot(){return {...value}},run,
    start(){if(enabled&&!timer&&!closed){void run();timer=setInterval(()=>void run(),60000);timer.unref()}},
    async close(){closed=true;clearInterval(timer);stopRun?.();request?.destroy();await running},
  };
}
