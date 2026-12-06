'use strict';
let assignmentSearch='';
let assignmentData={customers:[],licenses:[],accounts:[]};
const priorAssignmentRefresh=refresh;
refresh=async function(options={}) {
 if(adminMode&&user?.role==='admin') {
  const owner=user.id,next=await api('/api/admin/customer-assignments');
  if(user?.id!==owner||options.canRender&&!options.canRender())return false;
  assignmentData=next;
 }
 return priorAssignmentRefresh(options);
};
customers=function(){
 return `<section class="panel"><div class="panel-heading"><div><h2>客户与账号分配</h2><p class="panel-subtitle">选择客户，匹配有效授权和可用账号。客户端打开「我的账号」后自动同步；收到时间以客户端实际读取为准。</p></div></div><label class="field">查找客户<input type="search" data-customer-search value="${esc(assignmentSearch)}" placeholder="输入客户邮箱" autocomplete="off"></label><div class="table-wrap"><table class="portal-table"><thead><tr><th>客户</th><th>客户端授权</th><th>已分配账号</th><th>接收状态</th><th>操作</th></tr></thead><tbody>${assignmentData.customers.map(u=>{
 const ls=assignmentData.licenses.filter(l=>l.user_id===u.id),accounts=assignmentData.accounts.filter(a=>a.user_id===u.id&&a.status==='assigned');
 return `<tr data-assignment-customer="${esc(u.email.toLowerCase())}" ${u.email.toLowerCase().includes(assignmentSearch.toLowerCase())?'':'hidden'}><td>${esc(u.email)}<small>注册于 ${date(u.created_at)}</small></td><td>${ls.length?ls.map(l=>`${l.active?'有效':'已失效'} · ${l.expires?date(l.expires):'长期'}<small>${l.device?'设备已绑定':'等待客户端激活'}</small>`).join('<br>'):'尚未开通'}</td><td>${accounts.length?accounts.map(a=>`${esc(a.email)}<small>${esc(a.product_id)} · 有效至 ${date(a.expires_at)}</small>`).join('<br>'):'尚未分配'}</td><td>${accounts.length?accounts.map(a=>a.received_at?`客户端已收到<small>${date(a.received_at)}</small>`:'等待客户端同步').join('<br>'):'—'}</td><td>${button('分配账号',`data-customer-assign="${esc(u.id)}"`,'primary')} ${button('查看订单',`data-customer="${esc(u.email)}"`)}</td></tr>`;
 }).join('')||'<tr><td colspan="5">暂无客户，请先在客户中心注册。</td></tr>'}</tbody></table></div><p class="password-tip">账号供给中只有有效、未分配且登录资料已就绪的库存会出现在分配列表。客户没有有效授权时，请先在对应订单中开通客户端授权。</p></section>`;
};
document.addEventListener('input',e=>{
 if(e.target.matches('[data-customer-search]')){assignmentSearch=e.target.value;for(const row of document.querySelectorAll('[data-assignment-customer]'))row.hidden=!row.dataset.assignmentCustomer.includes(e.target.value.trim().toLowerCase());}
});
document.addEventListener('click',async e=>{
 const opener=e.target.closest('[data-customer-assign]');
 if(opener){
  const u=assignmentData.customers.find(u=>u.id===opener.dataset.customerAssign);if(!u)return;
  const licenses=assignmentData.licenses.filter(l=>l.user_id===u.id&&l.can_assign),stock=assignmentData.accounts.filter(a=>a.can_assign);
  const options=(rows)=>rows.map(([id,label])=>`<option value="${esc(id)}">${esc(label)}</option>`).join('');
  modal('给客户分配账号',`<p>客户：<strong>${esc(u.email)}</strong></p>${!licenses.length?'<p role="status">该客户尚无有效客户端授权，请先在订单与交付中开通。</p>':!stock.length?'<p role="status">暂无可分配账号，请先在账号供给中准备库存和登录资料。</p>':`<label class="field">客户端授权<select id="assign-license">${options(licenses.map(l=>[l.id,`${l.expires?'有效至 '+date(l.expires):'长期授权'} · 订单 ${l.order_id}`]))}</select></label><label class="field">分配账号<select id="assign-stock">${options(stock.map(a=>[a.id,`${a.email} · ${a.product_id} · 有效至 ${date(a.expires_at)}`]))}</select></label><p class="password-tip">确认后，该账号只交付给上述客户的所选授权。已经分配的账号请通过换号流程处理。</p><p class="form-error" role="alert" id="assign-error"></p>${button('确认分配',`data-confirm-customer-assign="${esc(u.id)}"`,'primary')}`}`);
 }
 const submit=e.target.closest('[data-confirm-customer-assign]');if(!submit||submit.disabled)return;
 const error=document.querySelector('#assign-error');submit.disabled=true;submit.textContent='正在分配…';error.textContent='';
 try{
  const account=assignmentData.accounts.find(a=>a.id===document.querySelector('#assign-stock').value);
  await api('/api/admin/customer-assignments',{user_id:submit.dataset.confirmCustomerAssign,license_id:document.querySelector('#assign-license').value,account_id:account.id,version:account.version});
  M.close();await refresh();notify('已分配，等待该客户的客户端同步');
 }catch(err){error.textContent=err.message;submit.disabled=false;submit.textContent='确认分配';}
});
