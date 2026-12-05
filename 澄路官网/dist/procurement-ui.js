// Supplier bookkeeping is visible only in the operator portal.
(()=>{
 if(!adminMode)return;
 let procurementData={expenses:[],totals:[],account_costs:[],count:0,accounts_without_cost:0};
 const categoryNames={subscription:'会员订阅',mailbox:'邮箱服务',hosting:'服务器 / 域名',other:'其他支出'};
 const costMoney=(value,currency)=>`${esc(currency)} ${(value/100).toFixed(2)}`;
 const previousRefresh=refresh;
 refresh=async function(...refreshArgs){
  if(user?.role==='admin')procurementData=await api('/api/admin/procurement');
  else procurementData={expenses:[],totals:[],account_costs:[],count:0,accounts_without_cost:0};
  return previousRefresh(...refreshArgs);
 };
 function costSummary(){
  return `<section class="panel" data-cost-summary><div class="panel-heading"><h2>采购支出</h2>${button('登记已付支出','data-cost-action="payment"','primary')}</div><p class="panel-subtitle">客户付款进入你的收款账户；你另行向平台购买会员，并在这里登记实际支出。不同币种分别汇总，不折算利润。</p>${procurementData.totals.length?`<div class="table-wrap"><table class="portal-table mobile-money"><thead><tr><th>币种</th><th>已付支出</th><th>供应商已退款</th><th>净支出</th></tr></thead><tbody>${procurementData.totals.map(r=>`<tr>${moneyCell('币种',esc(r.currency))}${moneyCell('已付支出',costMoney(r.paid_cents,r.currency))}${moneyCell('供应商退款',costMoney(r.refunded_cents,r.currency))}${moneyCell('净支出',costMoney(r.net_cents,r.currency))}</tr>`).join('')}</tbody></table></div>`:'<p class="portal-empty">尚未登记采购支出，不能据此判断账号没有成本。</p>'}${procurementData.accounts_without_cost?`<p class="password-tip">${procurementData.accounts_without_cost} 个可用 / 已分配账号未登记会员支出，请核对是否遗漏；赠送权益不需要虚填费用。</p>`:''}</section>`;
 }
 const oldOverview=overview;
 overview=function(){return oldOverview()+(adminMode?costSummary():'');};
 const oldFinance=financeView;
 financeView=function(){return costSummary()+expenseRecords()+oldFinance();};
 function expenseRecords(){
  return `<section class="panel" data-cost-records><h2>采购明细与退款</h2><p class="panel-subtitle">显示最近 ${procurementData.expenses.length} 条，共 ${procurementData.count} 条；上方汇总包含全部有效记录。记错请作废后重记，实际收到供应商退款请另行登记。</p>${procurementData.expenses.length?`<div class="table-wrap"><table class="portal-table mobile-money"><thead><tr><th>发生时间 / 流水</th><th>供应商 / 用途</th><th>金额</th><th>关联 / 说明</th><th>状态 / 操作</th></tr></thead><tbody>${procurementData.expenses.map(r=>`<tr data-cost-record="${esc(r.id)}">${moneyCell('时间 / 流水',date(r.paid_at)+`<small>${esc(r.reference)}</small>`)}${moneyCell('供应商 / 用途',esc(r.supplier)+`<small>${esc(categoryNames[r.category]||r.category)}</small>`)}${moneyCell('金额',`${r.kind==='refund'?'退回 ':''}${costMoney(r.amount_cents,r.currency)}`)}${moneyCell('关联 / 说明',esc(r.email||r.batch_id||'公共支出')+`<small>${esc(r.note)}</small>`+(r.parent_id?`<small>原支出 ${esc(r.parent_id)}</small>`:''))}${moneyCell('状态 / 操作',r.voided_at?`已作废<small>${esc(r.void_reason)}</small>`:`${r.kind==='refund'?'供应商退款已登记':'已付支出'}${r.refunded_cents?`<small>已退 ${costMoney(r.refunded_cents,r.currency)}</small>`:''}<div class="form-actions">${r.kind==='payment'&&r.refunded_cents<r.amount_cents?button('登记供应商退款',`data-cost-action="refund" data-id="${esc(r.id)}"`):''}${button('作废纠错',`data-cost-action="void" data-id="${esc(r.id)}"`)}</div>`)}</tr>`).join('')}</tbody></table></div>`:'<p class="portal-empty">暂无采购明细。</p>'}${procurementData.next_cursor?button('加载更早记录','data-cost-more="1"'):''}</section>`;
 }
 const oldSupply=supplyView;
 supplyView=function(){
  return oldSupply()+`<section class="panel"><div class="panel-heading"><h2>账号采购成本</h2>${button('登记已付支出','data-cost-action="payment"')}</div><p class="panel-subtitle">这里只合计直接关联账号的支出与供应商退款；公共邮箱、服务器和域名费用未分摊。</p>${procurementData.account_costs.length?procurementData.account_costs.map(r=>`<div class="renewal-record"><strong>${esc((opsData.accounts||[]).find(a=>a.id===r.account_id)?.email||r.account_id)}</strong><small>累计净支出 ${costMoney(r.net_cents,r.currency)}</small></div>`).join(''):'<p class="portal-empty">暂无已登记的账号采购成本。</p>'}</section>`;
 };
 function localTime(){const d=new Date();return new Date(d-d.getTimezoneOffset()*60000).toISOString().slice(0,16);}
 function confirmation(text){return `<label class="field"><span><input name="confirmed" type="checkbox" required> ${text}</span></label>`;}
 document.addEventListener('click',async event=>{
  const more=event.target.closest('[data-cost-more]');
  if(more){
   if(more.disabled||!procurementData.next_cursor)return;
   more.disabled=true;
   try{
    const previous=procurementData, next=await api('/api/admin/procurement/history/'+previous.next_cursor);
    if(procurementData!==previous||view!=='finance')return;
    procurementData={...next,expenses:[...previous.expenses,...next.expenses]};render();
   }catch(error){notify(error.message);}
   finally{if(more.isConnected)more.disabled=false;}
   return;
  }
  const b=event.target.closest('[data-cost-action]');if(!b)return;
  const action=b.dataset.costAction,record=procurementData.expenses.find(r=>r.id===b.dataset.id);
  if(action==='void'){
   if(!record)return;
   modal('作废记账记录',form('cost-void',`<p>${esc(record.supplier)} · ${costMoney(record.amount_cents,record.currency)}。原记录和原因会保留；作废不会向供应商退款，也不会更改客户余额或账号权益。</p>`+field('reason','纠错原因','textarea')+confirmation('确认原记账有误，需要作废'), '确认作废',`data-id="${esc(record.id)}"`));return;
  }
  if(action!=='payment'&&action!=='refund')return;
  if(action==='refund'&&!record)return;
  const targets=[['','公共支出（不关联账号）'],...(opsData.accounts||[]).map(a=>['account:'+a.id,a.email+' · '+a.product_id]),...(opsData.batches||[]).map(a=>['batch:'+a.id,'邮箱批次 '+a.id])];
  const details=action==='payment'?selectField('category','支出用途',Object.entries(categoryNames))+field('supplier','实际收款方 / 供应商')+selectField('currency','实际付款币种',[['CNY','人民币 CNY'],['USD','美元 USD'],['EUR','欧元 EUR'],['GBP','英镑 GBP'],['HKD','港币 HKD']])+selectField('target','关联账号或邮箱批次',targets):`<p>原支出：${esc(record.supplier)} · ${costMoney(record.amount_cents,record.currency)}<br>本次最多登记：${costMoney(record.amount_cents-record.refunded_cents,record.currency)}。供应商退款与客户退款分别记账。</p>`;
  modal(action==='payment'?'登记已付采购支出':'登记供应商退款',form('cost-record','<p>仅登记已经发生的款项，不会调用外部支付或改变会员有效期。请勿填写密码、会话密钥或银行卡信息。</p>'+details+field('amount',action==='payment'?'实付金额（所选币种）':`实收退款金额（${record.currency}）`,'number')+field('paid_at','实际发生时间（本机时区）','datetime-local',localTime())+field('reference',action==='payment'?'付款流水 / 发票编号':'供应商退款流水号')+field('note','购买内容 / 说明','textarea')+confirmation(action==='payment'?'已核对实际付款金额和收款方':'已核对供应商退款实际到账'), '确认登记',`data-kind="${action}" data-parent="${esc(record?.id||'')}"`));
  if(action==='payment'&&b.dataset.account)M.querySelector('[name=target]').value='account:'+b.dataset.account;
 });
 document.addEventListener('submit',async event=>{
  const f=event.target.closest('form[data-form^="cost-"]');if(!f)return;
  event.preventDefault();if(f.dataset.busy)return;
  const b=f.querySelector('[type=submit]');f.dataset.busy='1';b.disabled=true;
  try{
   const d=Object.fromEntries(new FormData(f));d.confirmed=f.elements.confirmed.checked;let path='/api/admin/procurement';
   if(f.dataset.form==='cost-void'){path+='/void';d.id=f.dataset.id;}
   else{
    const decimal=/^(\d{1,7})(?:\.(\d{1,2}))?$/.exec(d.amount);
    if(!decimal)throw Error('金额最多填写两位小数');
    d.amount_cents=Number(decimal[1])*100+Number((decimal[2]||'').padEnd(2,'0'));
    d.paid_at=new Date(d.paid_at).toISOString();d.kind=f.dataset.kind;d.parent_id=f.dataset.parent;
    const [type,id]=(d.target||'').split(':');if(type==='account')d.account_id=id;if(type==='batch')d.batch_id=id;
    f.dataset.requestKey ||= crypto.randomUUID();d.request_key=f.dataset.requestKey;
   }
   await api(path,d);M.close();await refresh();notify('采购账目已更新');
  }catch(error){f.querySelector('.form-error').textContent=error.message;}
  finally{delete f.dataset.busy;if(b.isConnected)b.disabled=false;}
 });
})();
