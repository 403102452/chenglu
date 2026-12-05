/* Server quotes and locks money. Browser input never determines settlement. */
const claudeRefundBasis={membership:'Claude 会员分项',order:'整笔套餐订单'};
const claudeRefundStates={requested:'待核验与退款',completed:'已完成退款',rejected:'申请未通过'};
const claudeCoverageStates={monitoring:'正在登记',expired:'记录已到期',stopped:'已停止续期','needs-recheck':'待重新核验'};
function claudeCoverageEvidence(c){
 let evidence;try{evidence=JSON.parse(c.coverage_evidence||'{}')}catch{return ''}
 if(!evidence.coverageId)return '';
 return `<p>关联保障登记 ${esc(evidence.coverageId.slice(0,8))} · 第 ${esc(evidence.sequence)} 次采样 · ${date(evidence.receivedAt/1000)} 至 ${date(evidence.recordedUntil/1000)}</p><p>设备上报、服务端留存；不构成远程防篡改证明，仍须人工核验。</p>`;
}
const beforeClaudeRefundDetail=orderDetail;
orderDetail=function(o){
 const old=beforeClaudeRefundDetail(o),claims=o.claude_refund_claims||[];
 if(!o.products.some(p=>p.id==='claude')&&!claims.length)return old;
 const available=!adminMode&&['paid','delivering','delivered','completed'].includes(o.status)&&!claims.some(c=>c.state!=='rejected');
 const records=o.claude_coverages||[];
 const history=records.length?`<details class="coverage-history"><summary>保障登记记录（${records.length}）</summary><p>设备上报、服务端留存；记录中断不会自动补记，已登记时段也不代表自动获赔。</p>${records.map(r=>`<article><h3>${esc(claudeCoverageStates[r.phase]||'待核验')} · ${esc(r.id.slice(0,8))}</h3><p>最近收到 ${date(r.lastReceivedAt/1000)}；已登记至 ${date(r.recordedUntil/1000)}</p><p>退款基数：${esc(claudeRefundBasis[r.policy.basis]||'待核验')} · 每 ${esc(r.policy.sampleSeconds)} 秒采样，每次最多登记 ${esc(r.policy.leaseSeconds)} 秒</p><p>${esc(r.policy.terms)}</p></article>`).join('')}</details>`:'';
 return old+`<section class="panel"><h2>Claude 封号售后</h2><p>提交账号、事发时间和有效信誉检测记录，核对保障条件后按事发时的剩余服务期限处理。检测通过并不单独构成保障生效证明。</p>${history}${available?button('核算并申请封号退款',`data-claude-refund="${esc(o.id)}"`):''}${claims.map(c=>`<article class="refund-claim"><h3>${esc(claudeRefundStates[c.state]||c.state)}</h3><p>${esc(claudeRefundBasis[c.basis])} · 成交 ¥${(c.paid_cents/100).toFixed(2)} · ${c.state==='completed'?'已退':'锁定核算额'} ¥${(c.quoted_cents/100).toFixed(2)}</p><p>事发 ${date(c.occurred_at)}；服务 ${date(c.term_start)} 至 ${date(c.term_end)}。按剩余秒数比例计算，不足一分舍去。</p>${claudeCoverageEvidence(c)}<p>${esc(c.reason)}</p>${c.review_note?`<p>审核说明：${esc(c.review_note)}</p>`:''}</article>`).join('')}</section>`;
};
let claudeRefundContext=null;
document.addEventListener('click',e=>{
 const b=e.target.closest('[data-claude-refund]');if(!b)return;
 const o=data.orders.find(o=>o.id===b.dataset.claudeRefund);if(!o)return;
 claudeRefundContext={order:o};
 modal('核算封号退款',form('access-claude-refund-when',
  '<p>请填写实际发生时间（按此浏览器本地时区）。仅接受最近 30 天的报告；网络错误或 HTTP 403 不等于账号被封。</p>'+field('occurred','封号发生时间','datetime-local'),'查找账号与检测记录'));
});
document.addEventListener('submit',async e=>{
 const f=e.target.closest('form[data-form^="access-claude-refund-"]');if(!f)return;e.preventDefault();
 const b=f.querySelector('[type=submit]');if(b.disabled)return;b.disabled=true;
 const error=f.querySelector('.form-error'),v=Object.fromEntries(new FormData(f)),ctx=claudeRefundContext;
 const send=(action,values)=>api(`/api/orders/${ctx.order.id}/action`,{...values,action,version:ctx.order.version});
 try{
  if(f.dataset.form==='access-claude-refund-when'){
   const occurred=Math.floor(new Date(v.occurred).getTime()/1000);if(!Number.isSafeInteger(occurred))throw Error('请选择有效时间');
   const result=await send('claude_refund_options',{occurred_at:occurred});ctx.occurred_at=occurred;
   if(!result.accounts.length||!result.receipts.length)throw Error('没有找到此时段属于本订单的账号或有效 IPQS 记录，请通过工单补充证据；免费基础筛查不能替代保障审核。');
   ctx.windows=(result.coverageWindows||[]).filter(w=>result.accounts.some(a=>a.id===w.accountId)&&result.receipts.some(r=>r.id===w.receiptId));
   if(result.coverageRequired&&!ctx.windows.length)throw Error('事发时要求保障登记，但未找到有效采样窗口。请通过工单人工核对，不能补记离线时段。');
   const windowField=ctx.windows.length?`<label>关联保障时段（自动关联账号和检测回执）<select name="coverage_window" ${result.coverageRequired?'required':''}><option value="">${result.coverageRequired?'请选择事发时段':'不关联登记，提交人工核对'}</option>${ctx.windows.map((w,i)=>`<option value="${i+1}">${esc(result.accounts.find(a=>a.id===w.accountId).email)} · ${date(w.receivedAt/1000)} 至 ${date(w.recordedUntil/1000)} · ${esc(w.coverageId.slice(0,8))}</option>`).join('')}</select></label>`:'';
   modal('选择账号与检测证据',form('access-claude-refund-choose',
    `<p>${esc(result.notice)}</p><p>当前退款基数：${esc(claudeRefundBasis[result.basis])}；关联登记时以当时接受的条款为准。</p>`+windowField+
    (result.coverageRequired?'':`<label>账号<select name="account_id" required>${result.accounts.map(a=>`<option value="${esc(a.id)}">${esc(a.email)} · ${esc(a.status)}</option>`).join('')}</select></label>`+
    `<label>事发时有效的 IPQS 记录<select name="receipt_id" required>${result.receipts.map(r=>`<option value="${esc(r.id)}">${date(r.issued_at/1000)} · ${esc(r.id.slice(0,8))}</option>`).join('')}</select></label>`)+
    field('reason','封号通知与经过（请勿填写密码、Session Key 或登录链接）','textarea'),'预览退款金额'));
  }else if(f.dataset.form==='access-claude-refund-choose'){
   if(v.coverage_window){const w=ctx.windows[Number(v.coverage_window)-1];if(!w)throw Error('保障记录已变化，请重新选择');v.coverage_id=w.coverageId;v.account_id=w.accountId;v.receipt_id=w.receiptId;}
   delete v.coverage_window;
   ctx.request={...v,occurred_at:ctx.occurred_at};const {quote}=await send('preview_claude_refund',ctx.request);ctx.quote=quote;
   const impact=quote.basis==='membership'?'该会员权益将进入退款处理，软件和网络分项保持原状态。':'整笔套餐将进入退款处理，对应账号、软件和网络授权将暂停；结算前须完成上游撤权。';
   modal('确认提交封号退款',form('access-claude-refund-confirm',
    `<p>退款基数：${esc(claudeRefundBasis[quote.basis])}，成交 ¥${(quote.paid_cents/100).toFixed(2)}。</p><p>事发 ${date(quote.occurred_at)}；服务 ${date(quote.term_start)} 至 ${date(quote.term_end)}。</p><p><strong>核算金额 ¥${(quote.quoted_cents/100).toFixed(2)}</strong>，按事发时剩余秒数比例计算，不足一分舍去。后续审核时间不影响此金额。</p><p>${impact}</p><p>此为待核验申请，并非自动获赔。商家须核验封号、保障资格与当时防护证据；外部付款仍需实际退款回执。</p><label><input type="checkbox" name="confirmed" required> 我已核对时间、金额和权益影响，确认提交申请</label>`,'提交待审核申请'));
  }else{
   await send('claude_refund',{...ctx.request,policy:ctx.quote.policy,basis:ctx.quote.basis,quoted_cents:ctx.quote.quoted_cents,confirmed:v.confirmed==='on'});
   M.close();await refresh();notify('申请已提交，待核验与实际退款');claudeRefundContext=null;
  }
 }catch(err){error.textContent=err.message;error.tabIndex=-1;error.focus()}finally{if(b.isConnected)b.disabled=false}
});
function appendClaudeRefundReview(o,f,componentID=null){
 if(!adminMode||!f||f.querySelector('[name=coverage_verified]'))return;
 const c=(o.claude_refund_claims||[]).find(c=>c.state==='requested'&&c.component_refund_id===componentID);if(!c)return;
 const amount=f.querySelector('[name=amount]');if(amount){amount.value=(c.quoted_cents/100).toFixed(2);amount.readOnly=true;}
 f.insertAdjacentHTML('afterbegin',`<p><strong>封号退款锁定金额：¥${(c.quoted_cents/100).toFixed(2)}</strong>（${esc(claudeRefundBasis[c.basis])}）。不得改成整单全额或按审核日重算。</p>`+claudeCoverageEvidence(c)+field('review_note','审核说明（客户可见，勿填访问凭据）','textarea')+'<label><input type="checkbox" name="coverage_verified" required> 已核验真实封号、保障资格，以及事发时防护和出口证据；没有仅凭 HTTP 403 或 IPQS 通过判定保障成立</label>');
}
const beforeClaudeRefundAction=actionForm;
actionForm=function(id,action){beforeClaudeRefundAction(id,action);if(action==='refund')appendClaudeRefundReview(data.orders.find(o=>o.id===id),M.querySelector('form'));};
document.addEventListener('click',e=>{
 const b=e.target.closest('[data-component-action="complete_component_refund"]');if(!b)return;
 appendClaudeRefundReview(data.orders.find(o=>o.id===b.dataset.orderId),M.querySelector('form'),b.dataset.refundId);
});
