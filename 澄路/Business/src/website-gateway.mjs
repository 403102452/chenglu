// Desktop loopback transport. Website is the sole issuer; no local Store,
// purchase simulation, signing key, payment callback or offline grant exists here.
import http from 'node:http';
import {readFileSync,openSync,fstatSync,readSync,closeSync,constants} from 'node:fs';
import {join,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
import {createPublicKey} from 'node:crypto';
const here=dirname(fileURLToPath(import.meta.url));
export function readAuthority(folder){
 const file=join(folder,'website-authority.json'),fd=openSync(file,constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK);
 let raw;try{const st=fstatSync(fd);if(!st.isFile()||st.uid!==process.getuid()||st.nlink!==1||(st.mode&0o077)||st.size<0||st.size>8192)throw Error('官网授权配置须为当前用户权限0600的常规文件');const data=Buffer.alloc(8193),count=readSync(fd,data,0,data.length,0);if(count>8192)throw Error('官网授权配置过大');raw=new TextDecoder('utf-8',{fatal:true}).decode(data.subarray(0,count))}finally{closeSync(fd)}
 const c=JSON.parse(raw),url=new URL(c.origin);
 if(Object.keys(c).some(k=>!['origin','publicKeyPEM','instanceId','localTest'].includes(k))||url.username||url.password||url.search||url.hash||url.pathname!=='/'||!((url.protocol==='https:'&&!c.localTest)||(c.localTest===true&&url.protocol==='http:'&&url.hostname==='127.0.0.1'))||!/^\w[\w-]{15,79}$/.test(c.instanceId||''))throw Error('官网授权地址或实例标识不正确');
 if(createPublicKey(c.publicKeyPEM).asymmetricKeyType!=='ed25519')throw Error('官网签名公钥不正确');
 return {...c,origin:url.origin};
}
export function createWebsiteGateway({folder,port=19443,fetcher=fetch}={}){
 const authority=readAuthority(folder);
 const allowed=new Map([
  ['POST /api/devices/activate','/api/client/activate'],
  ['GET /api/device/config','/api/client/device/config'],
  ['GET /api/device/ai-accounts','/api/client/device/ai-accounts'],
  ...['ai-accounts/launch','ai-accounts/login/start','ai-accounts/login/poll','ai-accounts/login/cancel','web-login'].map(x=>['POST /api/device/'+x,'/api/client/device/'+x]),
  ...['coverage/status','coverage/enroll','coverage/pulse','coverage/stop','preparation','reputation','screening-reputation','usage','notifications','line-feedback','network-status'].map(x=>['POST /api/device/'+x,'/api/client/device/'+x])
 ]);
 const server=http.createServer(async(req,res)=>{
  const json=(status,value)=>{res.writeHead(status,{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'});res.end(JSON.stringify(value))};
  res.setHeader('X-Content-Type-Options','nosniff');res.setHeader('Referrer-Policy','no-referrer');res.setHeader('X-Frame-Options','DENY');
  res.setHeader('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'");
  try{
   const localPort=server.address()?.port||port,host=req.headers.host,origin=req.headers.origin;
   if(!['127.0.0.1:'+localPort,'localhost:'+localPort].includes(host)||origin&&!['http://127.0.0.1:'+localPort,'http://localhost:'+localPort].includes(origin)||req.headers['sec-fetch-site']==='cross-site')return json(403,{error:'仅允许本机客户端访问'});
   const path=new URL(req.url,'http://'+host).pathname,key=req.method+' '+path;
   if(key==='GET /api/health')return json(200,{data:{ok:true,mode:'website-managed',instanceId:authority.instanceId,pid:process.pid,managed:process.env.CHENGLU_AGENT_MANAGED==='1',productionConfigured:!authority.localTest,networkVerified:false}});
   if(key==='GET /api/public')return json(200,{data:{mode:'website-managed',website:authority.origin,localTest:!!authority.localTest}});
   const assets={'/':'website-gateway.html','/website-gateway.js':'website-gateway.js','/device-binding.js':'device-binding.js','/style.css':'style.css'};
   if(req.method==='GET'&&assets[path]){res.writeHead(200,{'Content-Type':path.endsWith('.js')?'text/javascript; charset=utf-8':path.endsWith('.css')?'text/css; charset=utf-8':'text/html; charset=utf-8','Cache-Control':'no-store'});res.end(readFileSync(join(here,'../public',assets[path])));return}
   if(!allowed.has(key))return json(404,{error:'请到官网处理订单、账号和售后；本机不签发授权'});
   const chunks=[];let size=0;
   for await(const chunk of req){size+=chunk.length;if(size>32768)return json(413,{error:'请求过大'});chunks.push(chunk)}
   if(req.method==='POST'&&req.headers['content-type']!=='application/json')return json(415,{error:'需要 JSON 请求'});
   const headers={Accept:'application/json'};
   if(req.method==='POST')headers['Content-Type']='application/json';
   if(req.headers.authorization){if(!/^Bearer [A-Za-z0-9_-]{32,200}$/.test(req.headers.authorization))return json(401,{error:'设备凭据无效'});headers.Authorization=req.headers.authorization}
   const response=await fetcher(authority.origin+allowed.get(key),{method:req.method,headers,body:req.method==='POST'?Buffer.concat(chunks):undefined,redirect:'error',signal:AbortSignal.timeout(path==='/api/device/ai-accounts/login/poll'?20000:6500)});
   const parts=[];let bytes=0;
   for await(const chunk of response.body){bytes+=chunk.length;if(bytes>4*1024*1024)throw Error('size');parts.push(Buffer.from(chunk))}
   const result=JSON.parse(Buffer.concat(parts).toString('utf8'));
   json(response.status,result);
  }catch{json(503,{error:'官网授权服务暂不可用，请稍后重试；没有切换到本机测试授权'})}
 });
 server.requestTimeout=10000;server.headersTimeout=10000;server.maxRequestsPerSocket=100;
 return {server,store:{close(){}},authority};
}
