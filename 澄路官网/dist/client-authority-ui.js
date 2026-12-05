/* Order-bound desktop activation. Secrets are cleared on close/blur/timeout. */
const originalClientOrderDetail=orderDetail;
orderDetail=function(o){return originalClientOrderDetail(o)+`<section class="panel"><h2>客户端授权</h2><p>付款核实后开通。授权绑定一台电脑，账号会员与网络出口需分别完成交付。</p>${button(adminMode?'管理客户端授权':'查看激活码',`data-client-order="${esc(o.id)}"`)}</section>`};
let clientLicenseContext=null,clientCodeTimer=null,clientViewGeneration=0;
function clearClientCode(){clientViewGeneration++;clearTimeout(clientCodeTimer);const node=M.querySelector('[data-client-code]');if(node)node.textContent='激活码已隐藏，请重新验证查看';}
M.addEventListener('close',clearClientCode);window.addEventListener('blur',clearClientCode);document.addEventListener('visibilitychange',()=>{if(document.hidden)clearClientCode()});
async function showClientLicense(orderId){
 const response=await api(adminMode?'/api/admin/client/licenses':'/api/client/licenses');
 const l=response.licenses.find(x=>x.order_id===orderId);clientLicenseContext=l||{order_id:orderId};
 if(!l){modal('客户端授权',adminMode?form('access-client-issue','<p>仅已收款的软件或全套套餐可以开通；软件为永久授权，有付款前分项方案的全套为永久软件、首期网络 30 天；历史未分项订单仍按原授权期限。请核对订单方案后操作。</p><label><input name="confirmed" type="checkbox" required> 已核对订单中的客户端权益及期限</label>','开通授权'):'<p>商家尚未开通客户端授权，请等待交付或通过订单工单联系商家。</p>');return}
 const state=`<p>状态：${l.active?'可用':'已停止或待核对'} · ${l.expires?'到期：'+date(l.expires):'永久软件授权'} · ${l.device?'已绑定电脑':'尚未绑定电脑'}</p>`;
 const network=l.network_expires===null?'':`<p>网络期限：${l.network_expires?date(l.network_expires):'已到期或暂停'}${l.upstream_pending?' · 待完成上游撤权与重配':''}。实际可用性仍以客户端检测为准。</p>`;
 const actions=adminMode?`<div class="form-actions">${button('配置出口','data-client-action="exits"')}${button('续费接续','data-client-action="renew"')}${button('恢复 / 换机','data-client-action="recover"')}${button('停用授权','data-client-action="disable"')}</div>`:form('access-client-reveal',field('password','当前澄路密码','password'),'查看激活码')+'<p data-client-code role="status"></p>';
 modal('客户端授权',state+network+actions);
}
document.addEventListener('click',async e=>{
 const b=e.target.closest('[data-client-order],[data-client-action]');if(!b)return;
 b.disabled=true;
 try{
  if(b.dataset.clientOrder){await showClientLicense(b.dataset.clientOrder);return}
  const action=b.dataset.clientAction,l=clientLicenseContext;if(!l?.id)return;
  let content='';
  if(action==='exits')content='<p>填写供应商交付的出口 JSON。可共享固定出口 IP，每份授权必须使用独立凭据；HTTP / SOCKS5 必须含 username 和 password。客户端仍需实际检测；提交 [] 会撤销当前出口下发，并生成上游撤权任务。后台暂未接通远端限流与停用执行器，须在供应商处停用该用户并核验旧凭据失效。</p>'+field('exits','出口配置','textarea','[]');
  if(action==='renew')content=field('order_id','已收款的续费订单号');
  if(action==='recover')content='<p>确认客户身份后重新绑定。旧设备凭据立即失效，客户须重新领取激活码。上游节点凭据还需在供应商处轮换。</p>';
  if(action==='disable')content='<p>停止此授权后，后台不再下发配置。已签发配置最多有效 5 分钟；上游线路权限需另外回收。</p>';
  modal('更新客户端授权',form('access-client-update',content+'<label><input name="confirmed" type="checkbox" required> 已核对本次操作及交付对象</label>','确认操作',`data-action="${action}"`));
 }catch(error){notify(error.message)}finally{b.disabled=false}
});
document.addEventListener('submit',async e=>{
 const f=e.target.closest('form[data-form^="access-client-"]');if(!f)return;e.preventDefault();
 const b=f.querySelector('[type=submit]');if(b.disabled)return;b.disabled=true;
 const error=f.querySelector('.form-error');error.textContent='';const values=Object.fromEntries(new FormData(f)),context=clientLicenseContext;
 try{
  if(f.dataset.form==='access-client-reveal'){
   const generation=++clientViewGeneration;f.elements.password.value='';
   const value=await api('/api/client/licenses/reveal',{id:context.id,password:values.password});
   if(generation!==clientViewGeneration||!M.open||document.hidden)return;
   const node=M.querySelector('[data-client-code]');if(node){node.textContent=value.code;clientCodeTimer=setTimeout(clearClientCode,60000)}
  }else{
   if(f.dataset.form==='access-client-issue')await api('/api/admin/client/licenses',{order_id:context.order_id,confirmed:values.confirmed==='on'});
   else await api('/api/admin/client/licenses/update',{id:context.id,revision:context.revision,action:f.dataset.action,confirmed:values.confirmed==='on',...(values.order_id?{order_id:values.order_id}:{}),...(values.exits?{exits:JSON.parse(values.exits)}:{})});
   await showClientLicense(context.order_id);notify('客户端授权已更新');
  }
 }catch(err){error.textContent=err.message;error.tabIndex=-1;error.focus()}finally{b.disabled=false}
});
