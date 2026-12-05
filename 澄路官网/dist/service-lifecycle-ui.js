/* Financial operations are versioned on the server; no supplier calls from the browser. */
const componentNames={software:'软件',network:'网络',membership:'会员'},componentStates={active:'有效',refund_requested:'退款处理中',refunded:'已退款'};
const priorLifecycleDetail=orderDetail;
orderDetail=function(o){
 const rows=(o.components||[]).map(r=>`<tr><td>${componentNames[r.kind]}</td><td>¥${(r.amount_cents/100).toFixed(2)}</td><td>${r.days?r.days+' 天':'永久'}</td><td>${r.starts?date(r.starts):'待开通'}${r.expires?' 至 '+date(r.expires):''}</td><td>${componentStates[r.state]||esc(r.state)}</td><td>${!adminMode&&r.state==='active'&&['paid','delivering','delivered','completed'].includes(o.status)?button('申请此项退款',`data-component-action="component_refund" data-order-id="${esc(o.id)}" data-kind="${r.kind}"`):''}</td></tr>`).join('');
 const refunds=(o.component_refunds||[]).map(r=>`<p>${componentNames[r.kind]}退款：${esc(r.state==='requested'?'待处理':r.state==='completed'?'已完成':'未通过')} · 已退 ¥${(r.amount_cents/100).toFixed(2)}${adminMode&&r.state==='requested'?button('处理退款',`data-component-action="complete_component_refund" data-order-id="${esc(o.id)}" data-refund-id="${esc(r.id)}"`)+button('驳回申请',`data-component-action="reject_component_refund" data-order-id="${esc(o.id)}" data-refund-id="${esc(r.id)}"`):''}</p>`).join('');
 return priorLifecycleDetail(o)+`<section class="panel"><h2>分项权益与退款</h2><p>分项价格在付款前确认。整单退款会扣除已退金额；涉及线路或账号时，须完成上游撤权。</p>${rows?`<div class="table-wrap"><table class="portal-table"><thead><tr><th>权益</th><th>成交金额</th><th>期限</th><th>服务时间</th><th>状态</th><th>操作</th></tr></thead><tbody>${rows}</tbody></table></div>`:'<p>尚未确定分项价格。历史已付款订单保留原退款方式。</p>'}${refunds}${adminMode&&['pending_review','quoted','awaiting_payment'].includes(o.status)?button('确定分项金额',`data-component-action="allocate_components" data-order-id="${esc(o.id)}"`):''}${adminMode?button('查看上游撤权任务',`data-upstream-order="${esc(o.id)}"`):''}</section>`;
};
let lifecycleContext=null;
document.addEventListener('click',async e=>{
 const b=e.target.closest('[data-component-action],[data-upstream-order],[data-upstream-task]');if(!b)return;
 try{
  if(b.hasAttribute('data-upstream-order')){
   const {tasks}=await api('/api/admin/upstream-tasks');lifecycleContext={tasks};
   modal('上游撤权任务', '<p>已关联私有入口的任务由工作进程核验停用及存量连接回执；其他供应商仍需人工停用或轮换并验证旧凭据失效。未完成任务会阻止旧配置重新下发。</p>'+tasks.filter(t=>t.order_id===b.dataset.upstreamOrder).map(t=>`<section><h3>${esc(t.reason)}</h3><p>${esc(t.state)} · 尝试 ${t.attempts} 次</p><pre>${esc(JSON.stringify(t.resources,null,2))}</pre><p>${esc(t.receipt||t.note)}</p>${!['completed','cancelled'].includes(t.state)?button('记录处理结果',`data-upstream-task="${esc(t.id)}"`):''}</section>`).join(''));return;
  }
  if(b.dataset.upstreamTask){
   const t=lifecycleContext.tasks.find(t=>t.id===b.dataset.upstreamTask);lifecycleContext={task:t};
   const options=t.state==='working'?'<option value="completed">已完成并验证</option><option value="retry">失败，待重试</option>':'<option value="working">开始人工处理</option>';
   modal('记录供应商操作',form('access-lifecycle-task',`<label>结果<select name="state">${options}</select></label>`+field('note','操作说明（勿填密码）','textarea')+field('receipt','供应商工单号 / 操作回执（完成时必填）','text','',false)+'<label><input type="checkbox" name="confirmed"> 已在供应商处实际操作并验证旧凭据失效</label>','保存回执'));return;
  }
  const o=data.orders.find(o=>o.id===b.dataset.orderId),action=b.dataset.componentAction;lifecycleContext={order:o,action,kind:b.dataset.kind,refund_id:b.dataset.refundId};
  let content='';
  if(action==='allocate_components'){
   const sku=o.products[0]?.sku||'',kinds=sku==='software-lifetime'?['software']:sku.startsWith('renew-')?['network','membership']:['software','network','membership'];
   content=`<p>合计必须为 ¥${(o.amount_cents/100).toFixed(2)}。调整后客户须重新确认；期限按成交套餐记录。</p>`+kinds.map(k=>field(k,componentNames[k]+'金额（元）','text',String((o.components||[]).find(r=>r.kind===k)?.amount_cents/100||0))).join('')+'<label><input type="checkbox" name="confirmed" required> 已核对分项报价</label>';
  }else if(action==='component_refund')content='<p>此权益立即进入退款处理。会员退款不会停止软件；网络退款须回收线路。存在关联续费时须先处理续费。退共用线路的续费需轮换旧凭据，原网络服务可能暂停至新配置就绪。</p>'+field('reason','退款原因','textarea');
  else if(action==='reject_component_refund')content='<p>仅尚未开始的上游任务允许驳回；已经执行的撤权不能直接恢复旧凭据。</p>'+field('note','说明','textarea')+'<label><input type="checkbox" name="confirmed" required> 尚未在供应商处执行停用、回收或轮换</label>';
  else content=field('amount','实际退款金额（元）','text')+field('reference','实际退款凭据 / 余额退款说明','textarea')+'<p>外部付款须先实际退回并填写凭据；站内余额将由系统返还。分项金额不可超退。</p><label><input type="checkbox" name="confirmed" required> 已核对退款及上游撤权</label>';
  modal('分项权益',form('access-lifecycle-order',content,'确认处理'));
 }catch(error){notify(error.message)}
});
function lifecycleCents(v){if(!/^\d+(\.\d{1,2})?$/.test(v||''))throw Error('金额须为非负数字，最多两位小数');const [a,b='']=v.split('.');const n=Number(a)*100+Number(b.padEnd(2,'0'));if(!Number.isSafeInteger(n))throw Error('金额过大');return n}
document.addEventListener('submit',async e=>{
 const f=e.target.closest('form[data-form^="access-lifecycle-"]');if(!f)return;e.preventDefault();const submit=f.querySelector('[type=submit]');if(submit.disabled)return;submit.disabled=true;const error=f.querySelector('.form-error');error.textContent='';const v=Object.fromEntries(new FormData(f)),ctx=lifecycleContext;
 try{
  if(f.dataset.form==='access-lifecycle-task')await api('/api/admin/upstream-tasks/update',{...v,id:ctx.task.id,version:ctx.task.version,confirmed:v.confirmed==='on'});
  else{
   const payload={...v,action:ctx.action,version:ctx.order.version,kind:ctx.kind,refund_id:ctx.refund_id,confirmed:v.confirmed==='on',coverage_verified:v.coverage_verified==='on'};
   if(ctx.action==='allocate_components')payload.components=Object.fromEntries(Object.keys(componentNames).filter(k=>k in v).map(k=>[k,lifecycleCents(v[k])]));
   if(ctx.action==='complete_component_refund')payload.amount_cents=lifecycleCents(v.amount);
   await api(`/api/${adminMode?'admin/':''}orders/${ctx.order.id}/action`,payload);
  }
  M.close();await refresh();notify('已保存，待完成项仍会保留');
 }catch(err){error.textContent=err.message;error.tabIndex=-1;error.focus()}finally{submit.disabled=false}
});

const priorLifecycleActionForm=actionForm;
actionForm=function(id,action){
 priorLifecycleActionForm(id,action);
 if(action!=='accept_quote')return;
 const o=data.orders.find(o=>o.id===id),f=M.querySelector('form');
 if(f&&o?.components?.length)f.insertAdjacentHTML('afterbegin','<p>请确认以下成交分项及期限；退款按对应分项处理。</p><ul>'+o.components.map(r=>`<li>${componentNames[r.kind]}：¥${(r.amount_cents/100).toFixed(2)} · ${r.days?r.days+' 天':'永久'}</li>`).join('')+'</ul>');
};
