import {randomUUID} from 'node:crypto';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';
import {RefundRevocation} from './refund-revocation.mjs';
const day=86400000;
const need=(v,m,status=409)=>{if(!v)throw new Fault(status,m)};
const text=(v,name,max=100)=>{need(typeof v==='string'&&v.trim()&&v.length<=max,name+'不正确',400);return v.trim()};
export class Commerce {
  constructor(b){this.b=b;this.s=b.s;this.revocation=new RefundRevocation(b)}
  terms(l){return this.s.recordByID('license-terms',l.id+':terms')?.data||this.b.planTerms(this.s.get('SELECT * FROM plans WHERE id=?',l.plan_id))}
  fingerprint(l){return hash(JSON.stringify({id:l.id,plan:l.plan_id,state:l.state,starts:l.starts,expires:l.expires,terms:this.terms(l)}))}
  pendingUpgrades(uid){return this.s.records('upgrade-order',uid).filter(r=>['pending','offline-review'].includes(this.s.get('SELECT state FROM orders WHERE id=?',r.data.orderId)?.state))}
  hasPendingRefund(orderId){return this.s.records('refund').some(r=>r.data.orderId===orderId&&['pending','revoking'].includes(r.data.state))}
  remaining(amount,l,at=this.b.now()){
    if(l.expires===null)return {amount,totalDays:null,remainingDays:null};
    const totalDays=Math.max(1,Math.ceil((l.expires-l.starts)/day)),remainingDays=Math.min(totalDays,Math.max(0,Math.ceil((l.expires-Math.max(at,l.starts))/day)));
    return {amount:Number(BigInt(amount)*BigInt(remainingDays)/BigInt(totalDays)),totalDays,remainingDays};
  }
  refundableOrder(u,orderId){
    const o=this.b.owner(u,this.s.get('SELECT * FROM orders WHERE id=?',text(orderId,'订单')));need(o.state==='paid','仅已付款订单可退款');
    const l=this.s.get('SELECT * FROM licenses WHERE order_id=?',o.id);
    need(!l||l.state!=='superseded','此订单的剩余价值已折抵升级，不能重复退款');
    need(!this.pendingUpgrades(u.id).some(r=>r.data.sourceLicenseId===l?.id),'请先取消待付款升级订单，再申请退款');
    return {o,l};
  }
  refundQuote(u,input){
    const {o,l}=this.refundableOrder(u,input.orderId),terms=this.s.recordByID('order-terms',o.id+':terms')?.data||{},upgrade=this.s.recordByID('upgrade-order',o.id+':upgrade')?.data;
    const policy=o.kind==='recharge'?'full':terms.refundPolicy||'legacy-full';
    const cash=policy==='remaining_days'&&l?this.remaining(o.amount,l):{amount:o.amount,totalDays:null,remainingDays:null};
    const credit=upgrade&&l?this.remaining(upgrade.credit,l).amount:0;
    return {orderId:o.id,policy,paidAmount:o.amount,cashAmount:cash.amount,creditToWallet:credit,amount:cash.amount,totalDays:cash.totalDays,remainingDays:cash.remainingDays,calculatedAt:this.b.now(),canRequest:cash.amount+credit>0,testOnly:true,note:'按审核时的剩余天数核算，金额可能随时间减少；现金部分沿原测试渠道退回，升级折抵部分退至测试余额。不会恢复旧授权。'};
  }
  adminRefundQuote(admin,input){
    this.b.admin(admin);const r=this.s.recordByID('refund',text(input.refundId,'退款单'));need(r&&r.data.state==='pending','待审核退款单不存在',404);
    const q=this.reviewQuote(r);return {...q,cashAmount:Math.min(r.data.amount,q.cashAmount),creditToWallet:Math.min(r.data.creditToWallet||0,q.creditToWallet)};
  }
  reviewQuote(r){
    if(!r.data.claudeClaimId)return this.refundQuote({id:r.owner},{orderId:r.data.orderId});
    const claim=this.s.recordByID('claude-claim',r.data.claudeClaimId),{o}=this.refundableOrder({id:r.owner},r.data.orderId);
    need(claim&&claim.owner===r.owner&&claim.data.orderId===o.id&&claim.data.state==='pending'&&claim.data.amount===r.data.amount&&claim.data.creditToWallet===(r.data.creditToWallet||0)&&claim.data.amount<=o.amount,'保障退款凭据不一致');
    return {cashAmount:claim.data.amount,creditToWallet:claim.data.creditToWallet,calculatedAt:claim.data.occurredAt,policy:'remaining_milliseconds_at_ban',canRequest:true,testOnly:true};
  }
  requestRefund(u,input){
    need(!this.s.records('claude-claim',u.id).some(r=>r.data.orderId===input.orderId&&r.data.state==='pending'),'订单已有 Claude 保障申请，请先处理该申请');
    const prior=this.s.records('refund',u.id).find(r=>r.data.orderId===input.orderId&&['pending','revoking'].includes(r.data.state));if(prior)return {id:prior.id,...prior.data};
    const q=this.refundQuote(u,input);need(q.canRequest,'已无剩余可退款价值');
    return this.s.record('refund',randomUUID(),u.id,{orderId:q.orderId,reason:text(input.reason,'退款原因',2000),state:'pending',amount:q.cashAmount,creditToWallet:q.creditToWallet,quote:q,testOnly:true});
  }
  reviewRefund(admin,input){
    this.b.admin(admin);return this.s.transaction(()=>{
      const r=this.s.recordByID('refund',text(input.refundId,'退款单'));need(r,'退款单不存在',404);need(typeof input.approve==='boolean','缺少审核结果',400);
      if(r.data.state!=='pending'){
        need(input.approve?['approved','revoking'].includes(r.data.state):r.data.state==='rejected','退款已用其他结论处理，撤权开始后不能驳回');
        if(r.data.state==='revoking'&&this.revocation.ready(r))return this.finishRefund(r,admin);
        return this.refundResult(r);
      }
      const reason=text(input.reason,'审核说明',1000),o=this.s.get('SELECT * FROM orders WHERE id=?',r.data.orderId);
      let amount=r.data.amount,credit=r.data.creditToWallet||0;
      if(input.approve){
        const q=this.reviewQuote(r);amount=Math.min(amount,q.cashAmount);credit=Math.min(credit,q.creditToWallet);
        const l=this.s.get('SELECT * FROM licenses WHERE order_id=?',o.id);
        const gate=this.revocation.begin(r,l);
        this.stopRefundEntitlements(o,l,admin);
        this.s.record('refund',r.id,r.owner,{...r.data,state:'revoking',amount,creditToWallet:credit,reviewer:admin.id,reviewed:this.b.now(),reviewReason:reason,approvalQuote:q});
        const approved=this.s.recordByID('refund',r.id);
        this.s.audit(admin.id,'refund.approve',r.id,{amount,creditToWallet:credit,waitingForRevocation:!!gate});
        if(!gate)return this.finishRefund(approved,admin);
        this.b.afterSales.orderRefundPending(admin,o.id,r.id,reason,amount,credit);
        this.b.notice(o.user_id,'退款审核通过，等待线路撤权','批准金额已冻结；收到停用且存量连接归零的回执后才完成测试退款，当前尚未记账。');
        return this.refundResult(approved);
      }
      this.s.record('refund',r.id,r.owner,{...r.data,state:'rejected',reviewer:admin.id,reviewed:this.b.now(),reviewReason:reason});
      this.b.notice(o.user_id,'退款审核结果','测试退款未通过：'+reason);this.s.audit(admin.id,'refund.review',r.id,{state:'rejected',amount,creditToWallet:credit});return this.refundResult(this.s.recordByID('refund',r.id));
    });
  }
  refundResult(r){return {state:r.data.state,amount:r.data.amount,creditToWallet:r.data.creditToWallet||0,testOnly:true}}
  stopRefundEntitlements(o,l,admin){
    if(l){this.s.run("UPDATE licenses SET state='revoked' WHERE id=?",l.id);this.s.run('UPDATE devices SET revoked=1 WHERE license_id=?',l.id);this.s.run("UPDATE inventory SET state='quarantine',user_id=NULL,license_id=NULL WHERE license_id=?",l.id);this.b.managedExits.revokeLicense(l.id,admin.id,'订单退款撤销权益')}
    for(const c of this.s.records('claude-coverage',o.user_id))if(c.data.orderId===o.id&&c.data.state==='monitoring')this.s.record('claude-coverage',c.id,c.owner,{...c.data,state:'closed',stoppedAt:this.b.now()});
    this.s.bump();
  }
  finishRefund(record,admin){
    return this.s.transaction(()=>{
      const r=this.s.recordByID('refund',record.id);if(r.data.state==='approved')return this.refundResult(r);
      need(r.data.state==='revoking','退款未批准');this.b.admin(admin);
      const gate=this.revocation.get(r.id);need(!gate||this.revocation.ready(r),'仍需等待所有线路的停用及存量连接回执');
      const o=this.s.get('SELECT * FROM orders WHERE id=?',r.data.orderId);need(o?.state==='paid'&&o.user_id===r.owner,'退款订单状态已变化');
      const amount=r.data.amount,credit=r.data.creditToWallet||0,reason=r.data.reviewReason;
      need(Number.isSafeInteger(amount)&&amount>=0&&amount<=o.amount&&Number.isSafeInteger(credit)&&credit>=0,'批准金额无效');
      const claim=r.data.claudeClaimId&&this.s.recordByID('claude-claim',r.data.claudeClaimId);
      if(gate&&r.data.claudeClaimId)need(claim?.owner===r.owner&&claim.data.state==='revoking'&&claim.data.refundId===r.id&&claim.data.orderId===o.id&&claim.data.amount===amount&&claim.data.creditToWallet===credit,'保障退款关联已变化');
      if(o.kind==='recharge'){
        need(this.b.balance(o.user_id)>=amount,'充值余额已使用，无法全额原路退回');this.s.run('INSERT INTO ledger VALUES(?,?,?,?,?,?)',randomUUID(),o.user_id,o.id,-amount,'recharge-refund',this.b.now());
      }else if(this.s.get("SELECT id FROM ledger WHERE order_id=? AND kind='purchase'",o.id)&&amount>0)this.s.run('INSERT INTO ledger VALUES(?,?,?,?,?,?)',randomUUID(),o.user_id,o.id,amount,'purchase-refund',this.b.now());
      if(credit>0)this.s.run('INSERT INTO ledger VALUES(?,?,?,?,?,?)',randomUUID(),o.user_id,o.id,credit,'upgrade-credit-refund',this.b.now());
      this.s.run("UPDATE orders SET state='refunded',refunded=? WHERE id=?",this.b.now(),o.id);
      this.s.record('refund',r.id,r.owner,{...r.data,state:'approved',settledAt:this.b.now(),settledBy:admin.id,settlementError:null});
      if(gate)this.s.record('refund-revocation',gate.id,gate.owner,{...gate.data,settledAt:this.b.now(),evidence:gate.data.resources.map(resource=>({id:resource.id,...this.revocation.evidence(gate,resource)}))});
      this.s.bump();this.b.notice(o.user_id,'测试退款已完成',`原测试渠道 ${amount} 分，升级折抵退测试余额 ${credit} 分。`);
      this.s.audit(admin.id,'refund.review',r.id,{state:'approved',amount,creditToWallet:credit});
      this.b.afterSales.orderRefunded(admin,o.id,r.id,reason,amount,credit);
      if(claim?.data.state==='revoking'){
        this.s.record('claude-claim',claim.id,claim.owner,{...claim.data,state:'refunded',settledAt:this.b.now()});
        this.b.ticketState(admin,claim.data.ticketId,{state:'open'});this.b.replyTicket(admin,claim.data.ticketId,{body:'线路撤权已确认，Claude 保障测试退款已完成。批准金额按封号发生时冻结，等待撤权未扣减金额。'});this.b.ticketState(admin,claim.data.ticketId,{state:'closed'});
      }
      return this.refundResult(this.s.recordByID('refund',r.id));
    });
  }
  settleReadyRefunds(){
    for(const r of this.s.records('refund').filter(r=>r.data.state==='revoking')){
      if(!this.revocation.ready(r))continue;
      try{const admin=this.s.get('SELECT * FROM users WHERE id=?',r.data.reviewer);need(admin&&!admin.disabled,'批准人已不可用');this.finishRefund(r,admin)}
      catch{const current=this.s.recordByID('refund',r.id);this.s.record('refund',r.id,r.owner,{...current.data,settlementError:'结算未完成，请管理员核对后重试；未重复记账。'})}
    }
  }
  confirmRefundRevocation(admin,input){this.revocation.confirm(admin,input);this.settleReadyRefunds();return this.revocation.status(admin,input)}
  requireSource(u,sourceLicenseId,target){
    const l=this.b.owner(u,this.s.get('SELECT * FROM licenses WHERE id=?',text(sourceLicenseId,'原授权')));need(this.b.licenseActive(l)&&!l.trial&&l.order_id,'原授权不是可升级的有效付费授权');
    const old=this.terms(l),order=this.s.get('SELECT * FROM orders WHERE id=?',l.order_id);need(order?.state==='paid'&&!this.hasPendingRefund(order.id),'原订单已退款或正在退款审核');
    need(!this.s.records('claude-claim',u.id).some(r=>r.data.orderId===order.id&&r.data.state==='pending'),'原订单的 Claude 保障正在审核，请先处理后升级');
    need(target.id!==old.id&&target.tier>old.tier,'请选择更高等级的套餐');
    need(target.devices>=old.devices&&target.account>=old.account&&(target.managedExitSlots??0)>=(old.managedExitSlots??(old.account?1:0)),'升级不能减少设备、账号或出口名额');
    need(target.trafficLimitBytes===null||(old.trafficLimitBytes!==null&&old.trafficLimitBytes!==undefined&&target.trafficLimitBytes>=old.trafficLimitBytes),'升级不能降低月流量额度');
    need(!this.s.all("SELECT * FROM licenses WHERE user_id=? AND state='active' AND id!=?",u.id,l.id).some(x=>(x.plan_id===l.plan_id||x.plan_id===target.id)&&(x.expires===null||x.expires>this.b.now())),'存在已付款的同套餐续费或目标套餐，请先处理对应授权');
    return {l,old,order};
  }
  upgradeQuote(u,input){
    this.b.requireAgreement(u);this.b.reconcileRenewals(u.id);
    const p=this.s.get('SELECT * FROM plans WHERE id=? AND active=1',text(input.planId,'目标套餐'));need(p,'目标套餐不可用',404);const target=this.b.planTerms(p),{l,order}=this.requireSource(u,input.sourceLicenseId,target);
    need(!this.pendingUpgrades(u.id).some(r=>r.data.sourceLicenseId===l.id),'已有待付款升级，请先付款或取消');
    need(!this.s.all("SELECT * FROM orders WHERE user_id=? AND state IN ('pending','offline-review')",u.id).some(o=>[l.plan_id,target.id].includes(o.plan_id)),'请先取消原套餐或目标套餐的待付款订单');
    const previous=this.s.recordByID('upgrade-order',order.id+':upgrade')?.data,totalValue=order.amount+(previous?.credit||0),remaining=this.remaining(totalValue,l);
    const credit=l.expires===null?0:remaining.amount,amount=target.price-credit;need(amount>0,'目标套餐价格不高于剩余抵扣价值，请选择其他升级方案');
    const q={sourceLicenseId:l.id,sourceFingerprint:this.fingerprint(l),sourcePlanId:l.plan_id,target,credit,amount,remainingDays:remaining.remainingDays,preserveSource:l.expires===null,createdAt:this.b.now(),expiresAt:Math.min(this.b.now()+300000,l.expires??Infinity),policy:'local-upgrade-v1',testOnly:true};
    const prior=this.s.records('upgrade-quote',u.id);need(prior.filter(r=>r.data.createdAt>this.b.now()-3600000).length<60,'试算过于频繁，请稍后重试',429);
    const id=randomUUID();this.s.record('upgrade-quote',id,u.id,q);return {id,...q,note:'新套餐从付款时重新计期。有限期原授权停止使用，设备、账号和出口迁移；长期软件授权保留但不折抵。退款不恢复原授权，未使用的折抵价值退至测试余额。'};
  }
  createUpgrade(u,input){
    this.b.requireAgreement(u);need(input.confirmTest===true,'请确认本机测试升级规则',400);const key=text(input.requestKey,'请求编号'),quote=this.b.owner(u,this.s.recordByID('upgrade-quote',text(input.quoteId,'试算编号')));
    const existing=this.s.get('SELECT * FROM orders WHERE user_id=? AND request_key=?',u.id,key);
    if(existing){need(existing.kind==='upgrade'&&this.s.recordByID('upgrade-order',existing.id+':upgrade')?.data.quoteId===quote.id,'同一请求编号已用于其他订单');return existing}
    return this.s.transaction(()=>{
      const q=quote.data;need(q.expiresAt>this.b.now(),'试算已过期，请重新试算');const {l}=this.requireSource(u,q.sourceLicenseId,q.target);need(this.fingerprint(l)===q.sourceFingerprint,'原授权已变化，请重新试算');
      need(!this.pendingUpgrades(u.id).some(r=>r.data.sourceLicenseId===l.id),'已有待付款升级');
      need(!this.s.all("SELECT * FROM orders WHERE user_id=? AND kind='purchase' AND state IN ('pending','offline-review')",u.id).some(o=>[l.plan_id,q.target.id].includes(o.plan_id)),'请先处理原套餐或目标套餐的待付款订单');
      const oid=randomUUID();this.s.run('INSERT INTO orders(id,user_id,kind,plan_id,amount,state,request_key,created) VALUES(?,?,?,?,?,?,?,?)',oid,u.id,'upgrade',q.target.id,q.amount,'pending',key,this.b.now());
      this.s.record('order-terms',oid+':terms',u.id,q.target);this.s.record('upgrade-order',oid+':upgrade',u.id,{...q,orderId:oid,quoteId:quote.id});this.s.audit(u.id,'upgrade.order',oid,{sourceLicenseId:l.id,credit:q.credit,amount:q.amount});return this.s.get('SELECT * FROM orders WHERE id=?',oid);
    });
  }
  settleUpgrade(order){
    const r=this.s.recordByID('upgrade-order',order.id+':upgrade');need(r,'升级订单条款缺失');const q=r.data,u={id:order.user_id};need(q.expiresAt>this.b.now(),'升级试算已过期，请取消订单后重新试算');
    const {l}=this.requireSource(u,q.sourceLicenseId,q.target);need(this.fingerprint(l)===q.sourceFingerprint,'原授权已变化，升级未结算');
    need(this.s.get('SELECT COUNT(*) AS n FROM devices WHERE license_id=? AND revoked=0',l.id).n<=q.target.devices,'设备数量超过目标套餐');
    const lid=this.b.issueLicense(u.id,q.target,order.id,false,{startNow:true,deferAccount:true}),next=this.s.get('SELECT * FROM licenses WHERE id=?',lid);
    this.s.run('UPDATE devices SET license_id=? WHERE license_id=? AND revoked=0',lid,l.id);
    this.s.run("UPDATE inventory SET license_id=? WHERE license_id=? AND state='assigned'",lid,l.id);
    if(q.target.account&&!this.s.get("SELECT id FROM inventory WHERE license_id=? AND state='assigned'",lid)){const stock=this.s.get("SELECT id FROM inventory WHERE state='available' AND kind='test-account' ORDER BY created LIMIT 1");if(stock)this.s.run("UPDATE inventory SET state='assigned',license_id=?,user_id=? WHERE id=?",lid,u.id,stock.id)}
    this.b.managedExits.renew(u.id,l,next,q.target);
    // Move this month's metered bytes, keeping per-device cumulative cursors intact.
    // Do not double-count transferred usage in the account's monthly total.
    const period=new Date(this.b.now()).toISOString().slice(0,7),usage=this.s.recordByID('usage',l.id+':usage:'+period);
    if(usage){this.s.record('usage',lid+':usage:'+period,u.id,usage.data);this.s.run("DELETE FROM records WHERE kind='usage' AND id=?",usage.id)}
    if(!q.preserveSource)this.s.run("UPDATE licenses SET state='superseded' WHERE id=?",l.id);
    this.s.record('upgrade-order',order.id+':upgrade',u.id,{...q,settledAt:this.b.now(),newLicenseId:lid});this.s.bump();this.b.notice(u.id,'测试套餐已升级','设备、测试账号和已分配出口已迁移；客户端下次同步后使用新权益。旧的登录测试任务需重新创建。');this.s.audit(u.id,'upgrade.settle',order.id,{from:l.id,to:lid,credit:q.credit,sourcePreserved:q.preserveSource});
  }
}
