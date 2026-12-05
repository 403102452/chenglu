// Public data only. No credentials, commercial score, or platform guarantee.
import {readFileSync,statSync,lstatSync,mkdirSync,writeFileSync,renameSync,rmSync,existsSync,copyFileSync} from 'node:fs';
import {join,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
import {createHash,randomUUID} from 'node:crypto';
import {isIPv4} from 'node:net';
export const freePolicy=Object.freeze({version:'public-feeds-v1',maxAge:72*3600,ttl:86400000});
const ASN='https://github.com/sapics/ip-location-db/releases/download/latest/origin-asn-ipv4-num.csv',FEED='https://raw.githubusercontent.com/stamparm/ipsum/master/ipsum.txt',MAX=100*1024*1024;
const digest=b=>createHash('sha256').update(b).digest('hex');
const integer=x=>Number.isSafeInteger(x)&&x>=0&&x<=0xffffffff;
export function validateSnapshot(d){
 if(d?.schema!==1||d.policyVersion!==freePolicy.version||!Number.isFinite(d.generatedAt)||!Number.isFinite(d.expiresAt)||!Array.isArray(d.sources)||d.sources.length!==2)throw Error('snapshot');
 d.sources.forEach((s,i)=>{if(s.url!==[ASN,FEED][i]||!(/^[a-f0-9]{64}$/).test(s.sha256||'')||!(s.publishedAt>0&&s.publishedAt<=d.generatedAt))throw Error('source')});
 if(!(d.generatedAt>0&&d.generatedAt<d.expiresAt&&d.expiresAt<=Math.min(...d.sources.map(s=>s.publishedAt))+freePolicy.maxAge))throw Error('expiry');
 if(!Array.isArray(d.ranges)||!d.ranges.length||!d.blocklist||Array.isArray(d.blocklist)||!Object.keys(d.blocklist).length)throw Error('empty');
 let end=-1;for(const r of d.ranges){if(!Array.isArray(r)||r.length!==5||!r.slice(0,3).every(integer)||!(r[0]>end&&r[1]>=r[0])||!(/^(?:[A-Z]{2}|None)$/).test(r[3])||typeof r[4]!=='string'||r[4].length>1024)throw Error('range');end=r[1]}
 for(const [ip,count] of Object.entries(d.blocklist))if(!isIPv4(ip)||!Number.isSafeInteger(count)||count<1||count>1000)throw Error('feed');
 return d;
}
export function evaluateFree(d,ip,now=Date.now()){
 const base={provider:'Origin ASN + IPsum',policyVersion:freePolicy.version,evidenceType:'public-feed-screening',verdict:'unknown',reason:'免费检测数据已过期或时间异常，等待更新后复检。'};
 if(!(d.generatedAt*1000<=now&&now<d.expiresAt*1000))return base;
 Object.assign(base,{dataUpdatedAt:d.generatedAt*1000,dataExpiresAt:d.expiresAt*1000,datasetId:d.sources.map(s=>s.sha256.slice(0,16)).join(''),validUntil:Math.min(now+86400000,d.expiresAt*1000)});
 const count=d.blocklist[ip]||0,n=ip.split('.').reduce((v,p)=>v*256+Number(p),0);base.listHits=count;
 let lo=0,hi=d.ranges.length;while(lo<hi){const m=(lo+hi)>>>1;if(d.ranges[m][0]<=n)lo=m+1;else hi=m}
 const row=d.ranges[lo-1];if(row&&n<=row[1]&&row[2]>0)Object.assign(base,{asn:row[2],asnCountry:row[3]==='None'?undefined:row[3],organization:row[4]});
 if(count>=3)return {...base,verdict:'excluded',reason:`公开风险名单命中 ${count} 个来源，当前规则排除此出口；可更新数据后复检。`};
 if(count)return {...base,reason:`公开风险名单命中 ${count} 个来源，证据不足，暂待复检。`};
 if(!base.asn)return {...base,reason:'未命中公开风险名单，但缺少有效网络归属数据，暂待复检。'};
 return {...base,verdict:'passed',reason:'免费基础筛查通过：有网络归属记录，未命中当前公开风险名单；不含商业风险评分，不保证 Claude 可用或账号安全。'};
}
async function download(url){
 if(url===ASN){
  const meta=JSON.parse((await fetchBytes('https://api.github.com/repos/sapics/ip-location-db/releases/tags/latest')).body),asset=meta.assets.find(a=>a.browser_download_url===ASN);
  const result=await fetchBytes(url);if(asset?.digest!=='sha256:'+digest(result.body))throw Error('release digest');return {...result,modified:asset.updated_at};
 }
 return fetchBytes(url);
}
async function fetchBytes(url){
 let response=await fetch(url,{redirect:'manual',signal:AbortSignal.timeout(90000),headers:{'Accept-Encoding':'identity','User-Agent':'Chenglu-Free-IP/1.0'}});
 if([301,302,303,307,308].includes(response.status)&&url===ASN){const location=new URL(response.headers.get('location'));await response.body?.cancel();if(location.protocol!=='https:'||location.hostname!=='release-assets.githubusercontent.com')throw Error('redirect');response=await fetch(location,{redirect:'error',signal:AbortSignal.timeout(90000)})}
 if(!response.ok){await response.body?.cancel();throw Error('download')}
 let size=0;const parts=[];for await(const part of response.body){size+=part.length;if(size>32*1024*1024)throw Error('size');parts.push(Buffer.from(part))}
 return {body:Buffer.concat(parts),modified:response.headers.get('last-modified')};
}
function csvRow(line){
 const fields=[];let field='',quoted=false,closed=false;
 for(let i=0;i<line.length;i++){const c=line[i];if(quoted){if(c==='"'){if(line[i+1]==='"'){field+='"';i++}else{quoted=false;closed=true}}else field+=c}
 else if(c===','){fields.push(field);field='';closed=false}else if(c==='"'&&!field&&!closed){quoted=true}else if(closed){if(c!=='\r')throw Error('CSV')}else field+=c}
 if(quoted)throw Error('CSV');fields.push(field.replace(/\r$/,''));return fields;
}
export function parseSources(asn,feed,now=Date.now()){
 const ranges=[],blocklist=Object.create(null);let published;
 for(const line of asn.body.toString('utf8').trimEnd().split('\n')){const fields=csvRow(line);if(fields.length!==4)throw Error('row');ranges.push([...fields.slice(0,3).map(Number),'None',fields[3]])}
 for(const line of feed.body.toString('utf8').split('\n')){
  if(line.startsWith('# Last update: '))published=Date.parse(line.slice(15))/1000;
  if(!line||line.startsWith('#'))continue;
  const parts=line.trim().split(/\s+/);if(parts.length!==2||Object.hasOwn(blocklist,parts[0]))throw Error('feed');blocklist[parts[0]]=Number(parts[1]);
 }
 const asnTime=Date.parse(asn.modified)/1000,stamp=now/1000;
 if(ranges.length<10000||Object.keys(blocklist).length<1000||![published,asnTime].every(t=>Number.isFinite(t)&&stamp>=t&&stamp-t<=freePolicy.maxAge))throw Error('stale');
 return validateSnapshot({schema:1,policyVersion:freePolicy.version,generatedAt:stamp,expiresAt:Math.min(published,asnTime)+freePolicy.maxAge,sources:[{name:'Origin ASN',url:ASN,license:'PDDL-1.0',publishedAt:asnTime,sha256:digest(asn.body)},{name:'IPsum',url:FEED,license:'Unlicense',publishedAt:published,sha256:digest(feed.body)}],ranges,blocklist});
}
export class FreeScreening {
 constructor(folder,{path=process.env.CHENGLU_FREE_IP_DATA||join(folder,'free-ip','snapshot.json'),downloader=download}={}){this.path=path;this.downloader=downloader;this.lastAttempt=0;this.lastError=null}
 seed(){const bundled=join(dirname(fileURLToPath(import.meta.url)),'../data/free-ip-snapshot.json');if(existsSync(this.path)||!existsSync(bundled))return;try{const source=new FreeScreening('',{path:bundled});if(!source.status().configured)return;mkdirSync(dirname(this.path),{recursive:true,mode:0o700});copyFileSync(bundled,this.path,1)}catch{}}
 load(){const stat=statSync(this.path),id=`${stat.ino}:${stat.size}:${stat.mtimeMs}`;if(lstatSync(this.path).isSymbolicLink()||stat.size>MAX)throw Error('file');if(this.cached?.id===id)return this.cached.data;const envelope=JSON.parse(readFileSync(this.path,'utf8'));if(typeof envelope.payload!=='string'||digest(envelope.payload)!==envelope.sha256)throw Error('checksum');const data=validateSnapshot(JSON.parse(envelope.payload));this.cached={id,data};return data}
 status(now=Date.now()){try{const d=this.load();return {configured:d.generatedAt*1000<=now&&now<d.expiresAt*1000,updatedAt:d.generatedAt,expiresAt:d.expiresAt,rangeCount:d.ranges.length,listCount:Object.keys(d.blocklist).length,lastError:this.lastError}}catch{return {configured:false,lastError:this.lastError}}}
 lookup(ip,now=Date.now()){
  if(!isIPv4(ip))throw Error('IPv4');
  try{return evaluateFree(this.load(),ip,now)}catch{return {provider:'Origin ASN + IPsum',policyVersion:freePolicy.version,evidenceType:'public-feed-screening',verdict:'unknown',reason:'免费检测数据尚未就绪或校验失败，请稍后复检。'}}
 }
 async refresh(){
  if(this.pending)return this.pending;
  this.pending=(async()=>{let temp;try{
   this.lastAttempt=Date.now();const asn=await this.downloader(ASN),feed=await this.downloader(FEED),data=parseSources(asn,feed);
   const payload=JSON.stringify(data),out=JSON.stringify({sha256:digest(payload),payload});if(Buffer.byteLength(out)>MAX)throw Error('size');
   const folder=join(this.path,'..');mkdirSync(folder,{recursive:true,mode:0o700});temp=join(folder,'.snapshot-'+randomUUID());writeFileSync(temp,out,{mode:0o600,flag:'wx'});renameSync(temp,this.path);this.lastError=null;return true;
  }catch{this.lastError='更新失败，保留上一份有效数据；过期后停止签发通过结果。';return false}finally{if(temp)rmSync(temp,{force:true});this.pending=null}})();return this.pending;
 }
 start(){
  this.seed();
  const tick=()=>{const state=this.status();if(!state.configured||Date.now()/1000-state.updatedAt>=21600)this.refresh()};
  tick();const timer=setInterval(tick,3600000);timer.unref();return ()=>clearInterval(timer);
 }
}
