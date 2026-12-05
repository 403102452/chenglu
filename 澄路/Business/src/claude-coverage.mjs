import {randomUUID} from 'node:crypto';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {Fault} from './service.mjs';
import {hash} from './store.mjs';
import {Reputation,publicIPv4,reputationPolicy} from './reputation.mjs';
import {readNativeProtection,protectedGeneration} from './account-secrets.mjs';
const run=promisify(execFile),need=(ok,msg,status=409)=>{if(!ok)throw new Fault(status,msg)},text=(x,max=2000)=>{need(typeof x==='string'&&x.trim()&&x.length<=max,'内容为空或过长',400);return x.trim()};
export const coveragePolicy=Object.freeze({version:'claude-coverage-v1',target:'claude',refund:'remaining_milliseconds_at_ban',claimDays:30,leaseMs:60000,selfSuppliedAirports:true,testOnly:true});
// Independent, bounded checks through the current protected listener. No cookies,
// credentials, request-supplied host, redirects or direct-network fallback.
export async function probeClaude(status){
 need(Number.isInteger(status.mixedPort)&&status.mixedPort>=1024&&status.mixedPort<=65535,'防护代理端口不正确');
 const base=['--disable','-4','--silent','--proto','=https','--connect-timeout','3','--max-time','4','--max-filesize','4096','--noproxy','','--proxy',`socks5h://127.0.0.1:${status.mixedPort}`];
 const ip=await run('/usr/bin/curl',[...base,'--fail','https://api.ipify.org'],{timeout:4500,maxBuffer:8192});
 const head=await run('/usr/bin/curl',[...base,'--head','--suppress-connect-headers','--write-out','\nCLAUDE_STATUS:%{http_code}','https://claude.ai/login'],{timeout:4500,maxBuffer:16384});
 return {ip:ip.stdout.trim(),reachable:/CLAUDE_STATUS:2\d\d\s*$/.test(head.stdout)&&!/^cf-mitigated:\s*challenge/im.test(head.stdout)};
}
export function remainingAtBan(paid,starts,expires,occurredAt){
 need([paid,starts,expires,occurredAt].every(Number.isSafeInteger)&&paid>0&&expires>starts&&occurredAt>=starts&&occurredAt<expires,'封号时间不在有限期订单内',400);
 return Number(BigInt(paid)*BigInt(expires-occurredAt)/BigInt(expires-starts));
}
export class ClaudeCoverage {
 constructor(b,{protection=readNativeProtection,probe=probeClaude,...options}={}){this.b=b;this.s=b.s;this.reputation=new Reputation(b,options);this.protection=protection;this.probe=probe;this.monitorBusy=false;this.pendingScreens=new Map()}
 alive(u){need(this.s.get('SELECT disabled FROM users WHERE id=?',u.id)?.disabled===0,'账户已停用',403)}
 async screen(token,input,{probeProxy,signal}={}){
  const first=this.b.deviceAuth(token),ip=input.ip;
  need(publicIPv4(ip)&&/^[a-f0-9]{64}$/.test(input.sourceDigest||'')&&/^[a-zA-Z0-9-]{36}$/.test(input.reportId||''),'筛选上下文不正确',400);
  const key=first.device.id+':'+input.reportId+':'+ip;
  const prior=this.s.recordByID('claude-screen',key);
  if(prior&&prior.data.provider!=='IPQS'&&prior.data.expiresAt>this.b.now()+(input.renew===true?1800000:0)&&prior.data.sourceDigest===input.sourceDigest)return this.s.signed({id:prior.id,...prior.data});
  need(!this.pendingScreens.has(key),'此出口正在查询，请稍后重试');
  const recent=this.s.records('claude-screen',first.device.user_id).filter(r=>r.data.issuedAt>this.b.now()-3600000);need(recent.length<300,'每小时检测额度已用完',429);
  this.pendingScreens.set(key,true);
  try{
   const rep=await this.reputation.lookup(ip,{renew:input.renew===true,probeProxy,signal}),current=this.b.deviceAuth(token);
   need(current.device.id===first.device.id&&current.license.id===first.license.id,'设备授权已变化，请复检');
   const now=this.b.now(),data={schema:1,topic:'claude-screening',deviceId:current.device.id,licenseId:current.license.id,reportId:input.reportId,sourceDigest:input.sourceDigest,ip,verdict:rep.verdict,reason:rep.reason,reputationId:rep.id,policyVersion:rep.provider==='IPQS'?'ipqs-v1':rep.policyVersion,provider:rep.provider==='IPQS'?'ipqs':rep.provider,evidenceType:rep.provider==='IPQS'?'commercial-ip-reputation':rep.evidenceType,dataUpdatedAt:rep.dataUpdatedAt,dataExpiresAt:rep.dataExpiresAt,datasetId:rep.datasetId,listHits:rep.listHits,asn:rep.asn,asnCountry:rep.asnCountry,organization:rep.organization,evidenceMode:rep.evidenceMode,score:rep.score??null,timezone:rep.timezone??null,country:rep.country??null,issuedAt:now,expiresAt:rep.expiresAt,testOnly:true};
   this.s.record('claude-screen',key,current.device.user_id,data);return this.s.signed({id:key,...data});
  }finally{this.pendingScreens.delete(key)}
 }
 list(u,admin=false){if(admin)this.b.admin(u);return {policy:coveragePolicy,screens:this.s.records('claude-screen',admin?undefined:u.id).map(r=>({id:r.id,...r.data})),coverages:this.s.records('claude-coverage',admin?undefined:u.id).map(r=>({id:r.id,owner:r.owner,...r.data,current:r.data.coveredUntil>this.b.now()&&r.data.state==='monitoring'})),claims:this.s.records('claude-claim',admin?undefined:u.id).map(r=>({id:r.id,owner:r.owner,...r.data}))}}
 context(u,input){
  this.alive(u);this.b.requireAgreement(u);
  const screen=this.b.owner(u,this.s.recordByID('claude-screen',input.screenId));
  need(screen.data.verdict==='passed'&&screen.data.expiresAt>this.b.now()&&screen.data.issuedAt<=this.b.now(),'节点信誉尚未通过或已过期');
  const device=this.b.owner(u,this.s.get('SELECT * FROM devices WHERE id=?',screen.data.deviceId));
  const account=this.b.owner(u,this.s.get('SELECT * FROM inventory WHERE id=?',input.accountId));
  const license=this.s.get('SELECT * FROM licenses WHERE id=?',device.license_id);
  need(!device.revoked&&this.b.licenseActive(license)&&license.id===screen.data.licenseId&&account.license_id===license.id&&account.state==='assigned','账号交付或设备授权不匹配');
  need(Number.isSafeInteger(license.expires)&&license.expires>license.starts&&!license.trial,'保障需关联有限期付费订单');
  const {o}=this.b.commerce.refundableOrder(u,license.order_id);need(!this.b.commerce.hasPendingRefund(o.id),'该订单已有退款审核');
  return {screen,device,account,license,order:o};
 }
 async enroll(u,input,{recordID,decorate}={}){
  need(input.accepted===true&&input.confirmTest===true&&input.policyVersion===coveragePolicy.version,'请确认当前 Claude 测试保障条款',400);
  const requestKey=text(input.requestKey,100),id=recordID||'coverage-'+hash(u.id+':'+requestKey),intent=hash(JSON.stringify([input.screenId,input.accountId]));
  const replay=this.s.recordByID('claude-coverage',id);if(replay){need(replay.owner===u.id&&replay.data.intent===intent,'请求编号已用于其他保障');return {id,...replay.data}}
  const first=this.context(u,input);let before,after;
  try{
   before=await this.protection();protectedGeneration(before,this.b.now());need(before.exitIPv4===first.screen.data.ip,'当前防护出口与信誉报告不同');
   const probe=await this.probe(before);need(probe.ip===before.exitIPv4&&probe.reachable===true,'当前出口或 Claude 入口未独立验证通过');
   after=await this.protection();protectedGeneration(after,this.b.now());need(after.generation===before.generation&&after.exitIPv4===before.exitIPv4,'验证期间防护会话发生变化');
  }catch(error){if(error instanceof Fault)throw error;throw new Fault(409,'无法独立验证系统防护和 Claude 入口，保障未生效')}
  return this.s.transaction(()=>{
   const replay=this.s.recordByID('claude-coverage',id);if(replay){need(replay.data.intent===intent,'请求编号已用于其他保障');return {id,...replay.data}}
   const x=this.context(u,input);need(x.license.id===first.license.id&&x.account.secret===first.account.secret,'交付已变化，请重新确认');
   const existing=this.s.records('claude-coverage',u.id).find(r=>r.data.accountId===x.account.id&&r.data.state==='monitoring'&&r.data.coveredUntil>this.b.now());need(!existing,'此账号已有生效中的保障，请查看现有记录');
   const now=this.b.now(),upgrade=this.s.recordByID('upgrade-order',x.order.id+':upgrade')?.data;
   const data={intent,target:'claude',accountId:x.account.id,label:x.account.label,deviceId:x.device.id,licenseId:x.license.id,orderId:x.order.id,ip:x.screen.data.ip,screenId:x.screen.id,reputationId:x.screen.data.reputationId,sourceDigest:x.screen.data.sourceDigest,evidenceMode:x.screen.data.evidenceMode,generation:after.generation,startsAt:now,lastVerifiedAt:now,coveredUntil:Math.min(now+coveragePolicy.leaseMs,x.license.expires,x.screen.data.expiresAt),reputationExpiresAt:x.screen.data.expiresAt,licenseStarts:x.license.starts,licenseExpires:x.license.expires,paidAmount:x.order.amount,upgradeCredit:upgrade?.credit||0,state:'monitoring',policy:coveragePolicy,testOnly:true};
   if(decorate)decorate(id,data,x);
   this.s.record('claude-coverage',id,u.id,data);this.b.notice(u.id,'Claude 测试保障已登记','自带机场同样纳入本机测试保障。按封号时剩余期限退款；请保持业务后台与系统防护运行。');this.s.audit(u.id,'claude.coverage',id,{ip:data.ip,evidenceMode:data.evidenceMode});return {id,...data};
  });
 }
 async monitor(){
  if(this.monitorBusy)return;this.monitorBusy=true;
  try{
   const rows=this.s.records('claude-coverage').filter(r=>r.data.state==='monitoring'&&!r.data.native);if(!rows.length)return;
   let status;try{status=await this.protection();protectedGeneration(status,this.b.now())}catch{status=null}
   for(const row of rows){
    const r=this.s.recordByID('claude-coverage',row.id);if(r?.data.state!=='monitoring')continue;
    const d=r.data,now=this.b.now(),device=this.s.get('SELECT * FROM devices WHERE id=?',d.deviceId),account=this.s.get('SELECT * FROM inventory WHERE id=?',d.accountId),license=this.s.get('SELECT * FROM licenses WHERE id=?',d.licenseId);
    const valid=status&&status.exitIPv4===d.ip&&status.generation===d.generation&&now>=d.lastVerifiedAt&&now<d.coveredUntil&&now<d.reputationExpiresAt&&device?.revoked===0&&device.license_id===d.licenseId&&account?.state==='assigned'&&account.license_id===d.licenseId&&this.b.licenseActive(license)&&this.s.get('SELECT disabled FROM users WHERE id=?',r.owner)?.disabled===0;
    // Never shorten an already granted interval or discard its evidence. A one
    // minute contractual grace window tolerates sampling; gaps are not backfilled.
    if(valid)this.s.record('claude-coverage',r.id,r.owner,{...d,lastVerifiedAt:now,coveredUntil:Math.min(now+coveragePolicy.leaseMs,d.licenseExpires,d.reputationExpiresAt)});
    else this.s.transaction(()=>{this.s.record('claude-coverage',r.id,r.owner,{...d,state:'needs-recheck',stoppedAt:now});this.b.notice(r.owner,'Claude 保障需要复检','出口、授权、防护或信誉有效期发生变化。已授予时段保留，后续时段需重新检测并登记。')});
   }
  }finally{this.monitorBusy=false}
 }
 claim(u,input){
  this.alive(u);need(input.confirmTest===true,'请确认测试退款申请',400);
  const occurredAt=input.occurredAt,reason=text(input.reason),key=text(input.requestKey,100),attachments=input.attachments||[];
  need(Array.isArray(attachments)&&attachments.length<=5,'证据附件过多',400);for(const a of attachments)this.b.owner(u,this.s.recordByID('attachment',a));
  const id='claude-claim-'+hash(u.id+':'+key),intent=hash(JSON.stringify([input.coverageId,occurredAt,reason,attachments]));
  return this.s.transaction(()=>{
   const prior=this.s.recordByID('claude-claim',id);if(prior){need(prior.owner===u.id&&prior.data.intent===intent,'请求编号对应其他申请');return {id,...prior.data}}
   const coverage=this.b.owner(u,this.s.recordByID('claude-coverage',input.coverageId)),c=coverage.data;
   need(Number.isSafeInteger(occurredAt)&&occurredAt>=c.startsAt&&occurredAt<c.coveredUntil&&occurredAt<=this.b.now()&&this.b.now()-occurredAt<=c.policy.claimDays*86400000,'封号时间不在已授予保障时段内，或超过30天申请期限');
   this.b.commerce.refundableOrder(u,c.orderId);need(!this.b.commerce.hasPendingRefund(c.orderId),'订单已有退款审核，请先处理原申请');
   const existing=this.s.records('claude-claim',u.id).find(r=>r.data.orderId===c.orderId);need(!existing,'此订单已有保障申请，请查看原申请或申诉');
   const amount=remainingAtBan(c.paidAmount,c.licenseStarts,c.licenseExpires,occurredAt),creditToWallet=c.upgradeCredit?remainingAtBan(c.upgradeCredit,c.licenseStarts,c.licenseExpires,occurredAt):0;need(amount+creditToWallet>0,'已无可退金额');
   const ticket=this.b.createTicket(u,{category:'退款与账号售后',title:'Claude 封号保障申请',body:reason,attachments});
   const data={intent,coverageId:coverage.id,accountId:c.accountId,label:c.label,orderId:c.orderId,occurredAt,reason,attachments,amount,creditToWallet,policyVersion:c.policy.version,state:'pending',ticketId:ticket.id,createdAt:this.b.now(),testOnly:true,evidenceMode:c.evidenceMode};
   this.s.record('claude-claim',id,u.id,data);this.s.audit(u.id,'claude.claim',id,{amount,occurredAt});return {id,...data};
  });
 }
 review(admin,input){
  this.b.admin(admin);need(input.confirmTest===true&&['approve','reject'].includes(input.decision),'请确认测试审核结论',400);const reason=text(input.reason,1000);
  return this.s.transaction(()=>{
   const r=this.s.recordByID('claude-claim',input.id);need(r,'申请不存在',404);const d=r.data;
   if(d.state!=='pending'){need(d.decision===input.decision,'该申请已用其他结论处理');return {id:r.id,...d}}
   let result={};
   if(input.decision==='approve'){
    need(input.evidenceVerified===true,'需先核验封号通知与发生时间，HTTP 403 不能作为封号证据',400);
    this.b.commerce.refundableOrder({id:r.owner},d.orderId);need(!this.b.commerce.hasPendingRefund(d.orderId),'订单已有其他退款申请');
    const refundId=randomUUID();this.s.record('refund',refundId,r.owner,{orderId:d.orderId,reason:d.reason,state:'pending',amount:d.amount,creditToWallet:d.creditToWallet,claudeClaimId:r.id,testOnly:true});
    result=this.b.commerce.reviewRefund(admin,{refundId,approve:true,reason});result.refundId=refundId;
   }
   const data={...d,state:input.decision==='approve'?'refunded':'rejected',decision:input.decision,reviewReason:reason,reviewer:admin.id,reviewedAt:this.b.now(),...result};
   // Commerce result.state is a payment status, not the claim status.
   data.state=input.decision==='approve'?(result.state==='revoking'?'revoking':'refunded'):'rejected';
   this.s.record('claude-claim',r.id,r.owner,data);
   this.b.ticketState(admin,d.ticketId,{state:'open'});this.b.replyTicket(admin,d.ticketId,{body:input.decision==='approve'?`保障审核通过：原测试渠道 ${data.amount} 分，升级折抵退测试余额 ${data.creditToWallet} 分。按封号发生时计算。`+(data.state==='revoking'?'等待线路撤权后才结算，当前尚未退款。':'测试退款已完成。'):'保障审核未通过：'+reason});if(data.state!=='revoking')this.b.ticketState(admin,d.ticketId,{state:'closed'});
   this.b.notice(r.owner,'Claude 保障审核结果',input.decision==='approve'?(data.state==='revoking'?'批准金额已冻结，等待线路撤权，尚未完成测试退款。':'测试退款已完成，关联授权已撤销。'):'审核未通过，可从保障记录补充证据申诉。');this.s.audit(admin.id,'claude.review',r.id,{decision:input.decision,amount:data.amount});return {id:r.id,...data};
  });
 }
 appeal(u,input){
  this.alive(u);const reason=text(input.reason);return this.s.transaction(()=>{
   const r=this.b.owner(u,this.s.recordByID('claude-claim',input.id));need(r.data.state==='rejected','仅未通过申请可申诉');need((r.data.appeals||[]).length<3,'已达三次申诉，请通过关联工单继续沟通');
   this.b.commerce.refundableOrder(u,r.data.orderId);need(!this.s.records('claude-claim',u.id).some(x=>x.id!==r.id&&x.data.orderId===r.data.orderId&&x.data.state==='pending'),'该订单已有其他审核');
   const data={...r.data,state:'pending',appeals:[...(r.data.appeals||[]),{reason,at:this.b.now(),previousReason:r.data.reviewReason}]};this.s.record('claude-claim',r.id,u.id,data);this.b.ticketState(u,data.ticketId,{state:'open'});this.b.replyTicket(u,data.ticketId,{body:'保障申诉：'+reason});return {id:r.id,...data};
  });
 }
}
