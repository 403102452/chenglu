import {randomUUID} from 'node:crypto';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';
const need=(v,m,status=409)=>{if(!v)throw new Fault(status,m)};
const text=(v,n,max=100)=>{need(typeof v==='string'&&v.trim()&&v.length<=max,n+'不正确',400);return v.trim()};

export class AfterSales {
  constructor(b){this.b=b;this.s=b.s}
  public(r){const {intent,...data}=r.data;return {id:r.id,owner:r.owner,...data,testOnly:true}}
  list(u,admin=false){if(admin)this.b.admin(u);return this.s.records('after-sales',admin?undefined:u.id).map(r=>this.public(r))}
  create(u,input){
    this.b.requireAgreement(u);need(input.confirmTest===true,'请确认这是本机测试售后',400);
    const accountId=text(input.accountId,'交付账号'),reason=text(input.reason,'问题说明',2000),key=text(input.requestKey,'请求编号');
    const rid='after-sales-'+hash(u.id+':'+key),intent=hash(JSON.stringify({accountId,reason}));
    return this.s.transaction(()=>{
      const prior=this.s.recordByID('after-sales',rid);
      if(prior){need(prior.data.intent===intent,'请求编号已用于其他售后内容');return this.public(prior)}
      this.b.reconcileRenewals(u.id);
      const account=this.b.owner(u,this.s.get('SELECT * FROM inventory WHERE id=?',accountId)),license=this.s.get('SELECT * FROM licenses WHERE id=?',account.license_id);
      need(account.state==='assigned'&&license?.user_id===u.id&&this.b.licenseActive(license),'账号不再属于有效交付，不能新建售后');
      const open=this.s.records('after-sales',u.id).find(r=>r.data.accountId===accountId&&r.data.state==='pending');
      if(open)return this.public(open);
      need(this.s.records('after-sales',u.id).filter(r=>r.data.submittedAt>this.b.now()-3600000).length<10,'售后申请过于频繁，请稍后重试',429);
      const ticket=this.b.createTicket(u,{category:'退款与账号售后',title:'测试账号售后 · '+account.label.slice(0,70),body:reason});
      this.s.record('after-sales',rid,u.id,{accountId,label:account.label,licenseId:license.id,orderId:license.order_id,ticketId:ticket.id,reason,state:'pending',intent,submittedAt:this.b.now()});
      const t=this.s.recordByID('ticket',ticket.id);this.s.record('ticket',t.id,u.id,{...t.data,afterSalesId:rid});
      this.s.audit(u.id,'after-sales.create',rid,{accountId,ticketId:ticket.id});
      return this.public(this.s.recordByID('after-sales',rid));
    });
  }
  current(r){
    const account=this.s.get('SELECT * FROM inventory WHERE id=?',r.data.accountId),license=this.s.get('SELECT * FROM licenses WHERE id=?',r.data.licenseId);
    need(account?.state==='assigned'&&account.user_id===r.owner&&account.license_id===r.data.licenseId&&license?.order_id===r.data.orderId,'交付或授权已变化，请核对后驳回旧申请，用户可重新申请');
    need(!this.s.get('SELECT disabled FROM users WHERE id=?',r.owner)?.disabled,'用户已停用，请先核对账户');
    return {account,license};
  }
  quote(admin,input){
    this.b.admin(admin);const r=this.s.recordByID('after-sales',text(input.id,'售后编号'));need(r,'售后不存在',404);need(r.data.state==='pending','售后已经处理');this.current(r);
    need(r.data.orderId,'此交付没有可退款订单');
    return this.b.commerce.refundQuote({id:r.owner},{orderId:r.data.orderId});
  }
  review(admin,input){
    this.b.admin(admin);need(input.confirmTest===true,'请确认本机测试处理',400);
    const rid=text(input.id,'售后编号'),reason=text(input.reason,'处理说明',1000),decision=input.decision;
    need(['replace','refund','reject'].includes(decision),'处理方式不正确',400);
    return this.s.transaction(()=>{
      const r=this.s.recordByID('after-sales',rid);need(r,'售后不存在',404);
      if(r.data.state!=='pending'){
        need(r.data.decision===decision&&(decision!=='replace'||r.data.replacementId===input.inventoryId),'售后已用其他方式处理');return this.public(r);
      }
      if(decision==='reject'){this.finish(admin,r,'reject',{reason});return this.public(this.s.recordByID('after-sales',rid))}
      const {license}=this.current(r);
      if(decision==='replace'){
        need(this.b.licenseActive(license),'授权已失效，不能换号');
        need(!license.order_id||!this.b.commerce.hasPendingRefund(license.order_id),'订单正在退款，请先处理退款');
        this.b.replaceAccount(admin,{accountId:r.data.accountId,inventoryId:text(input.inventoryId,'替换库存'),reason});
      }else{
        const q=this.quote(admin,{id:rid});need(q.canRequest,'已无剩余可退款价值');
        const refund=this.b.requestRefund({id:r.owner},{orderId:r.data.orderId,reason:'账号售后：'+reason});
        this.b.reviewRefund(admin,{refundId:refund.id,approve:true,reason});
      }
      return this.public(this.s.recordByID('after-sales',rid));
    });
  }
  finish(admin,r,decision,result){
    const state={replace:'replaced',refund:'refunded',reject:'rejected'}[decision];
    const {reason,...outcome}=result;
    this.s.record('after-sales',r.id,r.owner,{...r.data,state,decision,...outcome,reviewReason:reason,reviewer:admin.id,reviewedAt:this.b.now()});
    const t=this.b.ticket(admin,r.data.ticketId);
    if(t.state==='closed')this.b.ticketState(admin,t.id,{state:'open'});
    const summary=decision==='replace'?'已更换测试账号，旧库存已隔离。':decision==='refund'?`已完成关联套餐的测试退款：原测试渠道${result.amount}分，折抵退余额${result.creditToWallet}分；套餐权益与设备已撤销。`:'申请未通过，可在工单补充情况后重新申请。';
    this.b.replyTicket(admin,t.id,{body:summary+'\n处理说明：'+result.reason});
    this.b.ticketState(admin,t.id,{state:'closed'});
    this.s.audit(admin.id,'after-sales.resolve',r.id,{decision,accountId:r.data.accountId,refundId:result.refundId??null,replacementId:result.replacementId??null});
  }
  accountReplaced(admin,accountId,replacementId,reason){
    for(const r of this.s.records('after-sales').filter(r=>r.data.state==='pending'&&r.data.accountId===accountId))this.finish(admin,r,'replace',{replacementId,reason});
  }
  orderRefunded(admin,orderId,refundId,reason,amount,creditToWallet){
    for(const r of this.s.records('after-sales').filter(r=>['pending','revoking'].includes(r.data.state)&&r.data.orderId===orderId))this.finish(admin,r,'refund',{refundId,reason,amount,creditToWallet});
  }
  orderRefundPending(admin,orderId,refundId,reason,amount,creditToWallet){
    for(const r of this.s.records('after-sales').filter(r=>r.data.state==='pending'&&r.data.orderId===orderId)){
      this.s.record('after-sales',r.id,r.owner,{...r.data,state:'revoking',decision:'refund',refundId,amount,creditToWallet,reviewReason:reason,reviewer:admin.id,reviewedAt:this.b.now()});
      this.b.ticketState(admin,r.data.ticketId,{state:'open'});this.b.replyTicket(admin,r.data.ticketId,{body:'退款审核通过，批准金额已冻结；正在等待线路撤权及存量连接处理，尚未完成测试退款。'});
    }
  }
}
