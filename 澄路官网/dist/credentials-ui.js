// Delivery secrets stay in memory for at most 60 seconds, never in localStorage.
let vaultToken='',vaultGeneration=0,vaultDeadline=0,vaultTimer,vaultPoll,vaultBusy=false;
function clearVault(){
 const token=vaultToken;vaultToken='';vaultGeneration++;clearTimeout(vaultTimer);clearInterval(vaultPoll);
 M.querySelectorAll('[data-vault-secrets]').forEach(node=>node.replaceChildren());
 M.querySelectorAll('form[data-form^="vault-"] input,form[data-form^="vault-"] textarea').forEach(node=>{node.value='';});
 if(token&&user)api('/api/ops/accounts/credentials/hide',{view_token:token}).catch(()=>{});
}
M.addEventListener('close',clearVault);
window.addEventListener('pagehide',clearVault);
window.addEventListener('blur',clearVault);
window.addEventListener('chenglu-protection-unavailable',clearVault);
document.addEventListener('visibilitychange',()=>{if(document.hidden)clearVault();});
async function pollVault(){
 if(!vaultToken||vaultBusy)return;
 if(performance.now()>=vaultDeadline){clearVault();return;}
 vaultBusy=true;const token=vaultToken;try{await api('/api/ops/accounts/credentials/status',{view_token:token});}catch{if(vaultToken===token)clearVault();}finally{vaultBusy=false;}
}
function passwordInput(name,label,required=true,limit=512){return `<label class="field">${label}<input name="${name}" type="password" maxlength="${limit}" autocomplete="off" ${required?'required':''}></label>`;}
function forwardedDeliveryNote(account){
 const mail=typeof integrationData==='undefined'?null:integrationData.integrations?.mail;
 if(mail?.provider!=='cloudflare'||account.email.split('@').pop().toLowerCase()!==String(mail.domain||'').toLowerCase())return '';
 return '<p class="info-banner" data-forwarded-delivery-note>这是 Cloudflare 转发地址，没有独立邮箱密码。Gmail 总收件箱密码属于后台配置，不是客户交付资料。如平台依赖邮件登录，请先在后台接通取件并实际验收，再勾选下方邮件登录选项。系统仅为所属客户的客户端自动处理本账号验证；仅保存资料不代表已完成一键登录验收。</p>';
}
document.addEventListener('click',async e=>{const b=e.target.closest('button');if(!b)return;
 if(b.dataset.vaultEdit){
  clearVault();const a=opsData.accounts.find(x=>x.id===b.dataset.vaultEdit);if(!a)return;
  modal('准备账号登录资料',form('vault-save',`<p>账号：<strong>${esc(a.email)}</strong> · ${esc(a.product_id)}</p><p>资料加密保存；客户通过客户端一键登录，邮件验证在后台自动处理。会话凭据只交给所属客户的隔离登录窗口，取件链接仅供后台保管。更新会完整替换旧资料，请重新填写要保留的内容。</p>`+forwardedDeliveryNote(a)+passwordInput('platform_password','平台密码（后台保管，不代表一键登录已接通）',false)+passwordInput('mailbox_password','独立邮箱密码（后台保管，转发地址留空）',false)+passwordInput('session_key','Session Key（加密保管，供客户端登录）',false,4096)+passwordInput('pickup_url','取件链接（仅后台保管，HTTPS）',false,2048)+`<label class="switch-field"><input type="checkbox" name="email_login" ${a.credentials?.email_login?'checked':''}>后台已验收：允许客户端自动处理邮件验证</label>`+field('instructions','登录与恢复权说明','textarea','',false)+`<label class="switch-field"><input type="checkbox" name="client_login" ${a.credentials?.client_login?'checked':''}>已实际验收此账号在客户端一键登录（当前 Claude 适配）</label>`+passwordInput('password','当前澄路管理员密码')+'<label class="switch-field"><input type="checkbox" name="confirmed" required>资料属于此账号，已实际核验</label>','加密保存',`data-id="${esc(a.id)}" data-version="${a.credentials?.version||0}"`));
 }
 if(b.dataset.vaultInspect){clearVault();modal('查看后台账号资料',form('vault-inspect','<p>仅展示已保存的资料，不代表会话有效或会员已开通；不会自动请求取件链接。</p>'+passwordInput('password','当前澄路管理员密码'),'确认查看',`data-id="${esc(b.dataset.vaultInspect)}"`));}
 if(b.dataset.vaultReveal){clearVault();modal('领取账号登录资料',form('vault-reveal','<p>请输入当前澄路账户密码确认身份。资料最多展示一分钟；离开页面后清除。</p>'+passwordInput('password','当前澄路账户密码'),'确认领取',`data-id="${esc(b.dataset.vaultReveal)}"`));}
 if(b.hasAttribute('data-vault-hide')){clearVault();M.close();}
});
document.addEventListener('submit',async e=>{
 const f=e.target.closest('form[data-form^="vault-"]');if(!f)return;e.preventDefault();if(f.dataset.busy)return;f.dataset.busy='1';const button=f.querySelector('[type="submit"]');button.disabled=true;
 const values=Object.fromEntries(new FormData(f));f.querySelectorAll('input[type="password"],textarea').forEach(el=>el.value='');const generation=++vaultGeneration;
 try{
  if(f.dataset.form==='vault-save'){
   await api('/api/admin/accounts/credentials',{...values,id:f.dataset.id,version:Number(f.dataset.version),confirmed:values.confirmed==='on',email_login:values.email_login==='on',client_login:values.client_login==='on'});M.close();await refresh();notify('登录资料已加密保存');
  }else{
   const result=await api(f.dataset.form==='vault-inspect'?'/api/admin/accounts/credentials/view':'/api/ops/accounts/credentials',{id:f.dataset.id,password:values.password});
   if(generation!==vaultGeneration||document.hidden||!M.open){api('/api/ops/accounts/credentials/hide',{view_token:result.view_token}).catch(()=>{});return;}
   const seconds=Math.max(0,Math.min(60,result.view_expires_at-result.server_time));vaultToken=result.view_token;vaultDeadline=performance.now()+seconds*1000;
   modal('账号登录资料',`<section data-vault-secrets><p>账号邮箱：<strong>${esc(result.email)}</strong></p>${result.platform_password?`<p>平台密码：<code>${esc(result.platform_password)}</code></p>`:''}${result.mailbox_password?`<p>邮箱密码：<code>${esc(result.mailbox_password)}</code></p>`:''}${result.email_login?'<p>邮件验证由客户端自动处理，客户无需取件。</p>':''}${result.session_key?`<p>Session Key（后台保管）：<code class="data-text">${esc(result.session_key)}</code></p>`:''}${result.pickup_url?`<p>取件链接（未验证）：<code class="data-text">${esc(result.pickup_url)}</code></p>`:''}<p class="data-text">${esc(result.instructions||'请按订单说明登录对应平台。')}</p><p>最多展示一分钟。已被看到或复制的资料不能从外部设备收回，退款时仍需商家在平台撤销权限。</p></section>${buttonHTML()}`);
   vaultTimer=setTimeout(clearVault,seconds*1000);vaultPoll=setInterval(pollVault,5000);
  }
 }catch(error){if(f.isConnected)f.querySelector('.form-error').textContent=error.message;}finally{for(const k of Object.keys(values))values[k]='';delete f.dataset.busy;if(button.isConnected)button.disabled=false;}
});
function buttonHTML(){return '<button type="button" class="portal-button" data-vault-hide>收起登录资料</button>';}
