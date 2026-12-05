/* Order-scoped terms and controller receipts; no credentials in the browser. */
const ingressPriorDetail=orderDetail;
const ingressStates={pending:'等待执行器',active:'已收到有效回执','quota-exhausted':'额度已用尽','revoke-pending':'等待停用回执',draining:'等待存量连接结束',stopped:'已确认停止','review-required':'需要人工核验',unknown:'状态未知'};
function ingressTermsText(p){
 if(!p)return '<p>尚未约定自营网络条款，不能自动开通。</p>';
 const cap=(v,u)=>v===null?'不限':esc(v)+' '+u;
 const uses={unspecified:'未约定',allowed:'允许',excluded:'不包含'};
 return `<dl><dt>每月 TCP 负载额度（UTC 自然月）</dt><dd>${cap(p.monthlyBytes,'字节')}</dd><dt>每用户速率 / 连接数</dt><dd>${cap(p.rateMbps,'Mbps')} / ${cap(p.connections,'个')}</dd><dt>超额处理</dt><dd>${p.overage==='suspend'?'暂停接入':'继续接入并生成额度提醒；客户端系统通知需授权'}</dd><dt>停用后的已有连接</dt><dd>${p.existingConnections==='disconnect'?'立即断开':'最多宽限 '+esc(p.graceSeconds)+' 秒'}</dd><dt>视频 / 下载</dt><dd>${uses[p.video]} / ${uses[p.downloads]}</dd></dl>`;
}
orderDetail=function(o){
 const jobs=(o.network_ingress||[]).map(j=>`<section><h3>${esc(j.name)}</h3><p>${esc(ingressStates[j.state]||'状态未知')} · ${j.checkedAt?'回执 '+new Date(j.checkedAt).toLocaleString():'无新鲜回执'}</p><p>${j.usage?`服务端 ${esc(j.usage.period)}：上传 ${esc(j.usage.uploadBytes)} 字节 / 下载 ${esc(j.usage.downloadBytes)} 字节；连接 ${esc(j.connections)}`:'用量及连接数未知'}</p><p>公网出口质量尚未验证；TCP 接入回执不能证明目标网站可正常访问。</p>${(j.quotaNotices||[]).map(n=>`<p>额度提醒：${esc(n.period)} · ${esc(n.quotaBytes)} 字节；${n.overage==='notify'?'按套餐继续接入':'按套餐暂停该线路'}（${esc(new Date(n.createdAt).toLocaleString())}）</p>`).join('')}${adminMode&&j.desiredActive?button('停用此用户接入',`data-ingress-action="cancel" data-job-id="${esc(j.id)}"`):''}</section>`).join('');
 return ingressPriorDetail(o)+`<section class="panel"><h2>自营网络权益</h2>${ingressTermsText(o.network_terms)}${jobs}<div class="form-actions">${adminMode&&['pending_review','quoted','awaiting_payment'].includes(o.status)?button('确定网络条款',`data-ingress-action="terms" data-order-id="${esc(o.id)}"`):''}${adminMode&&['paid','delivering','delivered','completed'].includes(o.status)?button('请求开通接入',`data-ingress-action="provision" data-order-id="${esc(o.id)}"`):''}${button('刷新执行状态','data-ingress-action="refresh"')}</div></section>`;
};
let ingressContext=null;
function ingressSelect(name,label,values,current){return `<label>${label}<select name="${name}" required><option value="" disabled ${!current?'selected':''}>请选择</option>${values.map(([v,label])=>`<option value="${v}" ${v===current?'selected':''}>${label}</option>`).join('')}</select></label>`}
document.addEventListener('click',async e=>{
 const b=e.target.closest('[data-ingress-action]');if(!b)return;b.disabled=true;
 try{
  const action=b.dataset.ingressAction;
  if(action==='refresh'){await refresh();return}
  if(action==='cancel'){ingressContext={action,id:b.dataset.jobId};modal('停用自营接入',form('access-ingress','<p>只停用这个用户的自营接入。新连接须由入口拒绝，已有连接按订单条款处理；收到执行器回执之前不会显示已停止。</p><label><input name="confirmed" type="checkbox" required> 确认停用</label>','请求停用'));return}
  const o=data.orders.find(x=>x.id===b.dataset.orderId);if(!o)return;
  ingressContext={action,orderId:o.id,version:o.version};
  if(action==='terms'){
   const p=o.network_terms||{},number=(name,label)=>`<label class="field">${label}<input type="number" name="${name}" value="${esc(p[name]??'')}" min="1" max="${name==='monthlyBytes'?'9007199254740991':name==='graceSeconds'?'86400':'1000000'}" step="1"></label>`;
   modal('付款前确定网络条款',form('access-ingress','<p>留空额度表示服务端不限，须明确确认。修改后客户需要重新接受方案。</p>'+number('monthlyBytes','每月 TCP 负载字节数（留空不限）')+number('rateMbps','每用户 Mbps（留空不限）')+number('connections','每用户连接数（留空不限）')+ingressSelect('overage','超额处理',[['suspend','暂停接入'],['notify','继续接入并生成额度提醒']],p.overage)+ingressSelect('existingConnections','停用存量连接',[['disconnect','立即断开'],['grace','按秒数宽限']],p.existingConnections)+number('graceSeconds','仅宽限策略填写秒数')+['video','downloads'].map(k=>ingressSelect(k,k==='video'?'视频用途':'下载用途',[['unspecified','未约定'],['allowed','允许'],['excluded','不包含（当前执行器不能开通此条款）']],p[k])).join('')+'<label><input name="confirmed" type="checkbox" required> 已核对不限额度、超限与用途范围</label>','保存并要求重新确认'));
  }else{
   const r=await api('/api/admin/client/licenses'),l=r.licenses.find(x=>x.order_id===o.id);
   if(!l)throw Error('请先开通客户端授权');ingressContext.licenseId=l.id;ingressContext.requestKey=crypto.randomUUID();
   modal('请求开通自营接入',form('access-ingress',ingressTermsText(o.network_terms)+field('name','出口显示名称','text','我的自营出口')+'<p>需要运营人员预先配置并运行私有入口工作进程。后台将生成独立凭据，收到执行器回执后才下发；客户端仍须检查出口质量。</p><label><input name="confirmed" type="checkbox" required> 按以上订单条款请求开通</label>','提交开通请求'));
  }
 }catch(err){notify(err.message)}finally{b.disabled=false}
});
document.addEventListener('submit',async e=>{
 const f=e.target.closest('form[data-form="access-ingress"]');if(!f)return;e.preventDefault();
 const b=f.querySelector('[type=submit]');if(b.disabled)return;b.disabled=true;
 const error=f.querySelector('.form-error'),v=Object.fromEntries(new FormData(f)),context=ingressContext;error.textContent='';
 try{
  const confirmed=v.confirmed==='on';
  if(context.action==='terms'){
   const policy={};for(const k of ['monthlyBytes','rateMbps','connections','graceSeconds'])policy[k]=v[k]===''?null:Number(v[k]);
   for(const k of ['overage','existingConnections','video','downloads'])policy[k]=v[k];
   await api('/api/admin/orders/'+context.orderId+'/action',{action:'network_terms',version:context.version,policy,confirmed});
  }else if(context.action==='cancel')await api('/api/admin/network/ingress/cancel',{id:context.id,confirmed});
  else await api('/api/admin/network/ingress/provision',{licenseId:context.licenseId,requestKey:context.requestKey,name:v.name,confirmed});
  M.close();await refresh();notify(context.action==='terms'?'网络条款已保存，等待客户确认':'请求已登记，请刷新查看实际执行状态');
 }catch(err){error.textContent=err.message;error.tabIndex=-1;error.focus()}finally{b.disabled=false}
});
