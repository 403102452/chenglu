import {FreeScreening,freePolicy} from './free-ip-screening.mjs';
import {randomUUID} from 'node:crypto';
import {isIPv4} from 'node:net';
import {fetchIPQSviaProbe} from './probe-ipqs.mjs';
import {Fault} from './service.mjs';
export const reputationPolicy=Object.freeze({version:'claude-ipqs-v1',maxScore:75,ttl:86400000,target:'claude'});
export function publicIPv4(ip){
 if(!isIPv4(ip||''))return false;const [a,b,c]=ip.split('.').map(Number);
 return a>0&&a<224&&![10,127].includes(a)&&!(a===100&&b>=64&&b<=127)&&!(a===169&&b===254)&&!(a===172&&b>=16&&b<=31)&&!(a===192&&[0,168].includes(b))&&!(a===198&&[18,19].includes(b))&&!(a===198&&b===51&&c===100)&&!(a===203&&b===0&&c===113);
}
export function evaluateReputation(raw,ip){
 const unknown={verdict:'unknown',reason:'信誉响应缺失或格式不完整，需要复检。'};
 if(raw?.success!==true||!Number.isFinite(raw.fraud_score)||raw.fraud_score<0||raw.fraud_score>100||!['tor','active_tor','recent_abuse','bot_status','proxy','vpn'].every(k=>typeof raw[k]==='boolean')||typeof raw.request_id!=='string'||raw.request_id.length>150||!raw.request_id||!(/^[A-Z]{2}$/).test(raw.country_code||'')||(raw.IP!==undefined&&raw.IP!==ip))return unknown;
 let timezone=null;try{if(typeof raw.timezone==='string'&&raw.timezone.length<=100&&raw.timezone!=='N/A')timezone=new Intl.DateTimeFormat('en',{timeZone:raw.timezone}).resolvedOptions().timeZone}catch{}
 const signals={timezone,score:raw.fraud_score,tor:raw.tor,activeTor:raw.active_tor,recentAbuse:raw.recent_abuse,bot:raw.bot_status,proxy:raw.proxy,vpn:raw.vpn,country:raw.country_code,requestId:raw.request_id};
 const reasons=[];if(raw.fraud_score>=reputationPolicy.maxScore)reasons.push(`风险分 ${raw.fraud_score} 达到本产品阈值 ${reputationPolicy.maxScore}`);if(raw.tor||raw.active_tor)reasons.push('Tor 风险信号');if(raw.recent_abuse)reasons.push('近期滥用记录');if(raw.bot_status)reasons.push('机器人滥用信号');
 return {...signals,verdict:reasons.length?'excluded':'passed',reason:reasons.length?'已隔离：'+reasons.join('；')+'。可稍后复检。':`风险分 ${raw.fraud_score}，符合当前信誉准入规则；这不是 Claude 封号概率，也不保证账号安全。`};
}
export class Reputation {
 constructor(b,{fetcher=fetch,proxyFetcher=fetchIPQSviaProbe,evidenceMode='live',freeOptions={}}={}){this.b=b;this.s=b.s;this.fetcher=fetcher;this.proxyFetcher=proxyFetcher;this.evidenceMode=evidenceMode;this.inflight=new Map();this.free=new FreeScreening(this.s.folder,freeOptions)}
 config(){return this.s.recordByID('reputation-settings','reputation-settings')?.data}
 status(admin){this.b.admin(admin);const ipqs=!!this.config()?.secret;return {configured:ipqs||this.free.status(this.b.now()).configured,ipqsConfigured:ipqs,provider:ipqs?'IPQS':'Origin ASN + IPsum',policy:ipqs?reputationPolicy:freePolicy,free:this.free.status(this.b.now()),evidenceMode:this.evidenceMode}}
 configure(admin,input){this.b.admin(admin);const key=input.apiKey;
  if(input.remove!==true&&!(typeof key==='string'&&/^[A-Za-z0-9_-]{12,256}$/.test(key)))throw new Fault(400,'API Key 格式不正确');
  this.s.transaction(()=>{this.s.record('reputation-settings','reputation-settings',null,{secret:input.remove?null:this.s.encrypt(key),revision:randomUUID()});this.s.audit(admin.id,'reputation.configure','IPQS',{configured:!input.remove})});return this.status(admin);
 }
 async lookup(ip,{renew=false,probeProxy,signal}={}){
  if(!publicIPv4(ip))throw new Fault(400,'需要公网 IPv4');
  const settings=this.config();
  if(!settings?.secret){const now=this.b.now(),result=this.free.lookup(ip,now);return {id:randomUUID(),ip,...result,evidenceMode:this.evidenceMode,checkedAt:now,expiresAt:Math.min(now+(result.verdict==='unknown'?30000:freePolicy.ttl),result.validUntil??now+30000)}}
  const revision=settings?.revision||'unconfigured',cacheKey=revision+':'+ip;
  const cached=this.s.records('ip-reputation').find(r=>r.data.ip===ip&&r.data.settingsRevision===revision&&r.data.policyVersion===reputationPolicy.version&&r.data.evidenceMode===this.evidenceMode&&r.data.checkedAt<=this.b.now()&&r.data.expiresAt>this.b.now());
  if(cached&&(!renew||cached.data.expiresAt-this.b.now()>1800000||this.b.now()-cached.data.checkedAt<300000))return {id:cached.id,...cached.data};
  if(this.inflight.has(cacheKey))return this.inflight.get(cacheKey);
  if(this.inflight.size>=4)throw new Fault(429,'信誉查询繁忙，请稍后复检');
  const task=this.query(ip,settings,{probeProxy,signal}).finally(()=>this.inflight.delete(cacheKey));this.inflight.set(cacheKey,task);return task;
 }
 async query(ip,settings,{probeProxy,signal}={}){
  let result={verdict:'unknown',reason:'尚未配置 IPQS API Key，未进行真实信誉查询。'};
  if(settings?.secret){
   const key=this.s.decrypt(settings.secret),url=new URL('https://ipqualityscore.com/api/json/ip/'+encodeURIComponent(key)+'/'+ip);
   url.searchParams.set('strictness','1');url.searchParams.set('allow_public_access_points','true');url.searchParams.set('lighter_penalties','true');
   try{
    const options={redirect:'error',signal:signal?AbortSignal.any([signal,AbortSignal.timeout(5000)]):AbortSignal.timeout(5000),headers:{Accept:'application/json'}};
    const response=probeProxy?await this.proxyFetcher(url,options,probeProxy):await this.fetcher(url,options);
    if(!response.ok){await response.body?.cancel();result={verdict:'unknown',reason:'信誉服务限流或暂不可用，请稍后复检。'}}
    else{
     const reader=response.body.getReader();let size=0,chunks=[];
     try{while(true){const {done,value}=await reader.read();if(done)break;size+=value.byteLength;if(size>32768)throw new Error('size');chunks.push(Buffer.from(value))}}finally{await reader.cancel()}
     result=evaluateReputation(JSON.parse(Buffer.concat(chunks).toString('utf8')),ip);
    }
   }catch{result={verdict:'unknown',reason:'信誉请求超时、返回异常或无法连接，请稍后复检。'}}
  }
  // Never publish a result produced by credentials that were replaced while awaiting I/O.
  if((this.config()?.revision||'unconfigured')!==(settings?.revision||'unconfigured'))throw new Fault(409,'信誉配置已改变，请重新检测');
  const now=this.b.now(),id=randomUUID(),data={ip,...result,provider:'IPQS',policyVersion:reputationPolicy.version,evidenceMode:this.evidenceMode,settingsRevision:settings?.revision||'unconfigured',checkedAt:now,expiresAt:now+(result.verdict==='unknown'?30000:reputationPolicy.ttl)};
  this.s.record('ip-reputation',id,null,data);return {id,...data};
 }
}
