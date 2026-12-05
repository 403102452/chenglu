import {hash} from './store.mjs';
import {Fault} from './service.mjs';
const need=(v,m,status=409)=>{if(!v)throw new Fault(status,m)};
const identity=r=>hash(JSON.stringify({id:r.id,owner:r.owner,username:r.data.username,binding:r.data.binding,fingerprint:r.data.fingerprint}));
const assignmentIdentity=r=>hash(JSON.stringify({id:r.id,owner:r.owner,licenseId:r.data.licenseId,stockId:r.data.stockId,exitId:r.data.exitId}));

// Internal gate records never enter customer config or refund list responses.
// Ingress evidence is authoritative; third-party evidence is explicitly manual.
export class RefundRevocation {
  constructor(b){this.b=b;this.s=b.s}
  get(id){return this.s.recordByID('refund-revocation',id+':revocation')}
  begin(refund,license){
    if(!license)return null;
    const assignments=this.s.records('exit-assignment',refund.owner).filter(r=>r.data.licenseId===license.id);
    const jobs=this.s.records('ingress-job',refund.owner).filter(r=>{
      // Renewal may already have migrated the assignment while the worker has
      // not yet refreshed its cached license ID. Do not stop a paid successor.
      const a=r.data.assignmentId&&this.s.recordByID('exit-assignment',r.data.assignmentId);
      return (a?.data.licenseId??r.data.licenseId)===license.id||assignments.some(a=>a.data.ingressJobId===r.id);
    });
    const resources=jobs.map(r=>({kind:'ingress',id:r.id,name:r.data.name,identity:identity(r)}));
    for(const a of assignments){
      if(a.data.ingressJobId){if(!resources.some(r=>r.id===a.data.ingressJobId))resources.push({kind:'ingress',id:a.data.ingressJobId,name:'缺失执行器任务',identity:null})}
      else resources.push({kind:'manual',id:a.id,name:this.s.recordByID('exit',a.data.exitId)?.data.name||'第三方线路',identity:assignmentIdentity(a)});
    }
    if(!resources.length)return null;
    const gate={licenseId:license.id,startedAt:this.b.now(),resources};
    this.s.record('refund-revocation',refund.id+':revocation',refund.owner,gate);
    for(const r of jobs)this.s.record('ingress-job',r.id,r.owner,{...r.data,cancelled:true,state:'revoke-pending',receipt:null,absenceVerifiedAt:null,checkedAt:null});
    return gate;
  }
  evidence(gate,resource){
    if(resource.kind==='manual'){
      const a=this.s.recordByID('exit-assignment',resource.id);
      const confirmed=a&&a.owner===gate.owner&&assignmentIdentity(a)===resource.identity&&!a.data.active&&resource.confirmation;
      return {ready:!!confirmed,state:confirmed?'manually-confirmed':'manual-evidence-required',source:'operator-attestation'};
    }
    const r=this.s.recordByID('ingress-job',resource.id),d=r?.data,v=d?.receipt,now=this.b.now();
    const bound=r&&r.owner===gate.owner&&identity(r)===resource.identity;
    const fresh=bound&&Number.isSafeInteger(d.checkedAt)&&d.checkedAt>=gate.data.startedAt&&now>=d.checkedAt&&now-d.checkedAt<15000;
    if(fresh&&d.cancelled&&d.state==='stopped'&&d.grantTrackingVersion===1&&d.grantAttemptedAt===null&&!d.assignmentId&&d.absenceVerifiedAt===d.checkedAt)return {ready:true,state:'never-granted',source:'authoritative-absence-and-local-grant-journal',checkedAt:d.checkedAt,connections:null};
    const valid=fresh&&v&&v.source==='ingress-authoritative'&&v.listener===true&&v.username===d.username&&v.binding===d.binding&&v.revision===d.remoteRevision&&v.epoch===d.remoteEpoch&&Number.isSafeInteger(v.measuredAt)&&Math.abs(now-v.measuredAt)<10000;
    const ready=!!(valid&&d.cancelled&&d.state==='stopped'&&v.enabled===false&&v.effective===false&&v.connections===0);
    return {ready,state:ready?'confirmed':!bound?'review-required':valid&&!v.enabled&&v.connections>0?'draining':'waiting',source:'ingress-authoritative',checkedAt:valid?d.checkedAt:null,connections:valid?v.connections:null};
  }
  ready(refund){const gate=this.get(refund.id);return !!gate&&gate.owner===refund.owner&&gate.data.resources.length>0&&gate.data.resources.every(r=>this.evidence(gate,r).ready)}
  status(admin,input){
    this.b.admin(admin);need(typeof input.refundId==='string'&&input.refundId.length<=100,'退款编号无效',400);const refund=this.s.recordByID('refund',input.refundId);need(refund,'退款单不存在',404);
    const gate=this.get(refund.id);
    return {refundId:refund.id,state:refund.data.state,amount:refund.data.amount,creditToWallet:refund.data.creditToWallet||0,settlementError:refund.data.settlementError||null,settledAt:gate?.data.settledAt??null,testOnly:true,resources:gate?.data.resources.map(r=>({id:r.id,name:r.name,kind:r.kind,...(gate.data.settledAt?gate.data.evidence.find(e=>e.id===r.id):this.evidence(gate,r))}))||[]};
  }
  confirm(admin,input){
    this.b.admin(admin);need(input.confirmTest===true,'请确认仅记录本机测试撤权证明',400);
    need(typeof input.evidence==='string'&&input.evidence.trim().length>=12&&input.evidence.length<=1000,'请填写已在供应商侧撤销原凭据及处理存量连接的依据（12–1000字）',400);
    return this.s.transaction(()=>{
      const refund=this.s.recordByID('refund',input.refundId),gate=refund&&this.get(refund.id);
      need(['revoking','approved'].includes(refund?.data.state)&&gate?.owner===refund.owner,'退款不在等待撤权阶段');
      const resource=gate.data.resources.find(r=>r.id===input.resourceId);need(resource?.kind==='manual','执行器线路必须取得真实停用回执，不能人工跳过');
      if(refund.data.state==='approved'){need(resource.confirmation,'已结算退款没有此项人工证明');return this.status(admin,input)}
      const a=this.s.recordByID('exit-assignment',resource.id);
      need(a&&a.owner===refund.owner&&!a.data.active&&assignmentIdentity(a)===resource.identity,'原分配记录已变化，需核对原凭据');
      if(!resource.confirmation){
        resource.confirmation={actor:admin.id,at:this.b.now(),evidence:input.evidence.trim()};
        this.s.record('refund-revocation',gate.id,gate.owner,gate.data);
        this.s.audit(admin.id,'refund.revocation.manual',refund.id,{assignmentId:resource.id,source:'operator-attestation'});
      }
      return this.status(admin,input);
    });
  }
}
