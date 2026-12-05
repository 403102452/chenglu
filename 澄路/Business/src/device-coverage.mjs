import {randomUUID} from 'node:crypto';
import {Fault} from './service.mjs';
import {hash} from './store.mjs';
import {coveragePolicy} from './claude-coverage.mjs';
import {protectedGeneration} from './account-secrets.mjs';
const need=(ok,message,status=409)=>{if(!ok)throw new Fault(status,message)};
const uuid=x=>typeof x==='string'&&/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/.test(x);
const canonical=x=>JSON.stringify(x,Object.keys(x).sort());
const fields=(v,names)=>need(v&&typeof v==='object'&&!Array.isArray(v)&&Object.keys(v).sort().join(',')===names.split(' ').sort().join(','),'保障请求字段无效',400);
// Local sandbox shares the native wire protocol, not a production indemnity.
export class DeviceCoverage {
 constructor(coverage){this.c=coverage;this.b=coverage.b;this.s=coverage.s;this.budgets=new Map()}
 identity(token){const x=this.b.deviceAuth(token),u=this.s.get('SELECT * FROM users WHERE id=?',x.device.user_id);this.b.requireAgreement(u);return {...x,u}}
 policy(){
  let row=this.s.recordByID('native-coverage-policy','native-coverage-policy');
  if(!row){const p={id:randomUUID(),createdAt:this.b.now(),sampleSeconds:20,leaseSeconds:60,terms:'仅限本机沙箱测试：每 20 秒采样，每次最多登记 60 秒。停止或失联不再续报，已授予窗口保留，离线时段不补记。按封号发生时剩余订单有效期核算测试退款，需人工审核；无真实赔付承诺。',basis:'order',evidenceType:'device-reported',intervalRule:'server-received-no-backfill',stopRule:'preserve-granted-window',manualReviewRequired:true};this.s.record('native-coverage-policy','native-coverage-policy',null,p);row=this.s.recordByID('native-coverage-policy','native-coverage-policy')}
  return row.data;
 }
 meta(id){return this.s.recordByID('native-coverage','native-coverage:'+id)}
 public(id,d,m){
  const phase=d.state==='monitoring'?(d.coveredUntil>this.b.now()?'monitoring':'expired'):d.state==='stopped'?'stopped':'needs-recheck';
  return {id,accountId:d.accountId,orderId:d.orderId,policy:m.policy,phase,reason:m.reason,startsAt:d.startsAt,lastReceivedAt:m.lastAt,recordedUntil:d.coveredUntil,sequence:m.sequence,receiptId:m.receiptId,evidenceType:'device-reported',manualReviewRequired:true};
 }
 signed(x,nonce,data){const now=this.b.now();return this.s.signed({schema:1,mode:'local-sandbox',testOnly:true,topic:'claude-coverage',deviceId:x.device.id,nonce,issuedAt:now,expiresAt:now+60000,...data})}
 rows(x){return this.s.records('native-coverage',x.u.id).filter(r=>r.data.deviceId===x.device.id&&r.data.tokenHash===x.device.token_hash).map(r=>{const c=this.s.recordByID('claude-coverage',r.data.coverageId);return c?this.public(c.id,c.data,r.data):null}).filter(Boolean).slice(0,50)}
 eligible(x){
  try{const {o}=this.b.commerce.refundableOrder(x.u,x.license.order_id);need(!this.b.commerce.hasPendingRefund(o.id)&&!x.license.trial&&Number.isSafeInteger(x.license.expires)&&x.license.expires>x.license.starts,'没有可登记的付费期限');
   return this.s.all("SELECT id,label,secret FROM inventory WHERE license_id=? AND user_id=? AND state='assigned' AND kind='claude-session'",x.license.id,x.u.id).slice(0,100).map(a=>({accountId:a.id,orderId:o.id,email:this.s.decrypt(a.secret).email,expiresAt:x.license.expires})).filter(a=>typeof a.email==='string'&&/^[^\s@]+@[^\s@]+$/.test(a.email));
  }catch{return []}
 }
 observation(v){fields(v,'phase generation exitIPv4 sourceDigest observedAt conflictFree claudeReachable');need(typeof v.phase==='string'&&uuid(v.generation)&&/^[a-f0-9]{64}$/.test(v.sourceDigest)&&Number.isSafeInteger(v.observedAt)&&this.b.now()-v.observedAt>=0&&this.b.now()-v.observedAt<=30000&&typeof v.conflictFree==='boolean'&&typeof v.claudeReachable==='boolean','防护采样格式或时间无效',400)}
 screen(x,id){const r=this.b.owner(x.u,this.s.recordByID('claude-screen',id));need(r.data.deviceId===x.device.id&&r.data.licenseId===x.license.id&&r.data.provider==='ipqs'&&r.data.policyVersion==='ipqs-v1'&&r.data.evidenceType==='commercial-ip-reputation'&&r.data.evidenceMode==='live'&&r.data.verdict==='passed'&&r.data.issuedAt<=this.b.now()&&r.data.expiresAt>this.b.now(),'需要当前设备有效的 IPQS 信誉回执');return r}
 match(obs,r){return obs.phase==='protected'&&obs.conflictFree&&obs.claudeReachable&&obs.exitIPv4===r.ip&&obs.sourceDigest===r.sourceDigest&&obs.generation===r.generation?.toLowerCase()}
 async probe(obs){
  try{const a=await this.c.protection();protectedGeneration(a,this.b.now());need(a.generation?.toLowerCase()===obs.generation&&a.exitIPv4===obs.exitIPv4,'实际防护状态不一致');const probe=await this.c.probe(a);need(probe.ip===a.exitIPv4&&probe.reachable===true,'出口或 Claude 入口复检未通过');const b=await this.c.protection();protectedGeneration(b,this.b.now());need(b.generation===a.generation&&b.exitIPv4===a.exitIPv4,'防护会话已改变')}
  catch{throw new Fault(409,'当前防护或出口未通过独立复检')}
 }
 async handle(token,action,input){
  need(this.b.mode==='local-sandbox','本机保障仅用于沙箱',403);
  const x=this.identity(token),now=this.b.now();
  for(const [id,v] of this.budgets)if(v.until<=now)this.budgets.delete(id);
  const budget=this.budgets.get(x.device.id)||{until:now+60000,count:0};need(budget.count<120,'设备保障请求过于频繁',429);budget.count++;this.budgets.set(x.device.id,budget);
  if(action==='status'){fields(input,'nonce');need(uuid(input.nonce),'请求编号无效',400);return this.signed(x,input.nonce,{configuration:{revision:1,enabled:true,policy:this.policy()},coverages:this.rows(x),eligibleAccounts:this.eligible(x)})}
  need(['enroll','pulse','stop'].includes(action),'保障接口不存在',404);
  need(uuid(input.requestId),'请求编号无效',400);
  if(action==='enroll')return this.enroll(token,x,input);
  return this.sample(token,x,input,action==='stop');
 }
 async enroll(token,x,input){
  fields(input,'requestId policyId accepted orderId accountId receiptId observation');this.observation(input.observation);
  const intent=hash(JSON.stringify([input.policyId,input.accepted,input.orderId,input.accountId,input.receiptId,canonical(input.observation)]));
  const h=hash(x.device.id+':'+input.requestId),id=[h.slice(0,8),h.slice(8,12),h.slice(12,16),h.slice(16,20),h.slice(20,32)].join('-');
  const prior=this.meta(id);if(prior){need(prior.data.tokenHash===x.device.token_hash&&prior.data.intent===intent,'请求编号已用于其他登记');return prior.data.enrollmentResponse}
  const p=this.policy();need(input.accepted===true&&input.policyId===p.id,'请确认当前本机测试条款',400);
  need(this.eligible(x).some(a=>a.accountId===input.accountId&&a.orderId===input.orderId),'账号或订单不属于当前设备有效权益',403);
  const screen=this.screen(x,input.receiptId);need(this.match(input.observation,{...screen.data,generation:input.observation.generation}),'采样与信誉出口不符');
  await this.c.enroll(x.u,{screenId:screen.id,accountId:input.accountId,accepted:true,confirmTest:true,policyVersion:coveragePolicy.version,requestKey:input.requestId},{recordID:id,decorate:(id,d)=>{
   const again=this.identity(token);need(again.device.id===x.device.id&&again.license.id===x.license.id,'设备绑定已变化');need(this.match(input.observation,d),'采样与实际防护不符');
   d.native=true;const m={coverageId:id,deviceId:x.device.id,tokenHash:x.device.token_hash,licenseId:x.license.id,intent,policy:p,sequence:0,receiptId:screen.id,lastAt:this.b.now(),reason:'',lastRequest:input.requestId,lastIntent:intent};
   m.response=this.signed(x,input.requestId,{coverage:this.public(id,d,m)});m.enrollmentResponse=m.response;
   this.s.record('native-coverage','native-coverage:'+id,x.u.id,m);this.s.record('native-coverage-sample',id+':0',x.u.id,{coverageId:id,sequence:0,receivedAt:this.b.now(),recordedUntil:d.coveredUntil,receiptId:screen.id,accepted:true});
  }});
  const saved=this.meta(id).data;need(saved.intent===intent,'请求编号已用于其他登记');return saved.enrollmentResponse;
 }
 async sample(token,x,input,stop){
  fields(input,stop?'requestId coverageId sequence reason':'requestId coverageId sequence receiptId observation');need(uuid(input.coverageId)&&Number.isSafeInteger(input.sequence)&&input.sequence>0,'采样序号或登记无效',400);
  if(stop)need(['paused','disconnected','conflict','exit-changed','user-stopped'].includes(input.reason),'停止原因无效',400);else this.observation(input.observation);
  const intent=hash(JSON.stringify([input.requestId,input.coverageId,input.sequence,stop?input.reason:input.receiptId,stop?null:canonical(input.observation)]));
  const load=()=>{const m=this.b.owner(x.u,this.meta(input.coverageId)),r=this.b.owner(x.u,this.s.recordByID('claude-coverage',input.coverageId));need(m.data.deviceId===x.device.id&&m.data.tokenHash===x.device.token_hash&&m.data.licenseId===x.license.id,'登记不属于当前设备',403);return {m,r}};
  const validate=m=>{if(input.sequence===m.sequence){need(m.lastRequest===input.requestId&&m.lastIntent===intent,'序号已用于其他请求');return m.response}need(input.sequence===m.sequence+1&&m.lastRequest!==input.requestId,'采样顺序已变化，请刷新');return null};
  const initial=load(),replay=validate(initial.m.data);if(replay)return replay;
  let reason=stop?input.reason:'';
  if(!stop){
   const d=initial.r.data,m=initial.m.data,now=this.b.now();
   if(d.state!=='monitoring'||now<m.lastAt||now>=d.coveredUntil)reason='sample-gap';
   else if(!this.match(input.observation,d))reason='context-changed';
   else{need(now-m.lastAt>=m.policy.sampleSeconds*1000,'采样过于频繁',429);try{this.screen(x,input.receiptId);await this.probe(input.observation)}catch{reason='protection-unavailable'}}
  }
  return this.s.transaction(()=>{
   const again=this.identity(token);need(again.device.id===x.device.id&&again.license.id===x.license.id,'设备绑定已变化');
   const {m:mr,r}=load(),m={...mr.data},d={...r.data},replay=validate(m);if(replay)return replay;const now=this.b.now();
   if(!stop&&!reason){
    if(d.state!=='monitoring'||now<m.lastAt||now>=d.coveredUntil)reason='sample-gap';
    else try{const c=this.c.context(x.u,{screenId:input.receiptId,accountId:d.accountId});this.screen(x,input.receiptId);need(c.order.id===d.orderId&&c.screen.data.ip===d.ip&&c.screen.data.sourceDigest===d.sourceDigest,'信誉或权益已改变');d.coveredUntil=Math.min(now+m.policy.leaseSeconds*1000,c.license.expires,c.screen.data.expiresAt);d.reputationExpiresAt=c.screen.data.expiresAt;m.receiptId=input.receiptId;d.screenId=input.receiptId}catch{reason='eligibility-changed'}
   }
   if(reason)d.state=stop?'stopped':'needs-recheck';
   m.lastAt=Math.max(now,m.lastAt);m.sequence=input.sequence;m.lastRequest=input.requestId;m.lastIntent=intent;m.reason=reason;
   d.lastVerifiedAt=m.lastAt;m.response=this.signed(x,input.requestId,{coverage:this.public(r.id,d,m)});
   this.s.record('claude-coverage',r.id,r.owner,d);this.s.record('native-coverage',mr.id,mr.owner,m);this.s.record('native-coverage-sample',r.id+':'+m.sequence,r.owner,{coverageId:r.id,sequence:m.sequence,receivedAt:now,recordedUntil:d.coveredUntil,receiptId:m.receiptId,accepted:!reason,reason});return m.response;
  });
 }
}
