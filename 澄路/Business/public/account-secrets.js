'use strict';
// Values live only in the open dialog. Tokens are not put in storage, URLs or logs.
function createAccountSecretView({dialog,api,esc,toast}){
 let current=null,sequence=0,timer;
 function revoke(state){if(state?.viewToken)api('/accounts/secrets/hide',{viewToken:state.viewToken}).catch(()=>{})}
 function clear(message=''){
  const old=current;current=null;sequence++;clearInterval(timer);old?.abort?.abort();
  if(dialog.querySelector('[data-account-secrets]')){dialog.close();dialog.replaceChildren()}
  revoke(old);if(message)toast(message);
 }
 function valid(s){return current===s&&dialog.open&&document.visibilityState==='visible'&&dialog.querySelector('[data-account-secrets]')}
 function timing(s,result,started){
  const received=performance.now(),elapsed=received-started;
  if(!Number.isFinite(result.serverTime)||!Number.isFinite(result.viewExpiresAt)||result.viewExpiresAt<=result.serverTime)throw new Error('查看有效期已失效');
  s.deadline=Math.min(s.deadline??Infinity,received+Math.min(300000,result.viewExpiresAt-result.serverTime)-elapsed);
  s.lease=received+5000;s.otpDeadline=result.otp?received+result.otp.expiresAt-result.serverTime-elapsed:0;
  if(result.otp&&(!/^\d{6}$/.test(result.otp.code)||result.otp.expiresAt<=result.serverTime||result.otp.expiresAt-result.serverTime>30000))throw new Error('验证码响应无效');
 }
 function drawCode(s,otp){const value=dialog.querySelector('[data-secret-code]');if(value)value.textContent=otp?.code||'未配置动态验证码';s.hasOTP=!!otp}
 async function refresh(manual=false){
  const s=current;if(!s?.viewToken||s.busy||!valid(s))return;s.busy=true;
  if(manual)dialog.querySelector('[data-secret-code]').textContent='正在刷新…';
  const started=performance.now();
  try{const result=await api('/accounts/secrets/refresh',{accountId:s.accountId,viewToken:s.viewToken},{signal:s.abort.signal});if(!valid(s))return;timing(s,result,started);drawCode(s,result.otp)}
  catch(error){if(current===s)clear('登录信息已收起：'+error.message)}finally{s.busy=false}
 }
 function tick(){
  const s=current;if(!s?.viewToken)return;
  if(!valid(s)){clear();return}const now=performance.now();
  if(now>=s.deadline||now>=s.lease){clear('查看已到期或无法持续确认防护，请重新查看。');return}
  const left=Math.max(0,Math.ceil((s.otpDeadline-now)/1000)),label=dialog.querySelector('[data-secret-left]');
  if(label)label.textContent=s.hasOTP?(left?left+'秒后更新':'验证码已过期，正在更新'):'此测试库存不含验证码密钥';
  if(s.hasOTP&&!left)dialog.querySelector('[data-secret-code]').textContent='已过期';
  if(now>=s.nextPoll){s.nextPoll=now+2000;refresh()}
 }
 function show(s,result,started){
  s.viewToken=result.viewToken;timing(s,result,started);
  if(typeof s.viewToken!=='string'||s.viewToken.length>100)throw new Error('查看凭据无效');
  if(result.kind==='claude-session'){
   dialog.innerHTML=`<section data-account-secrets><h2 id="dialog-title">Claude 账号交付</h2><p class="muted">最多显示5分钟，离开或防护失效即收起。Session Key 是敏感凭据，不要放入网址、工单或聊天。</p><dl><dt>注册邮箱</dt><dd>${esc(result.email)}</dd><dt>Session Key</dt><dd class="secret-wrap">${esc(result.sessionKey)}</dd></dl><span data-secret-code hidden></span><span data-secret-left hidden></span><button type="button" data-secret-refresh hidden>刷新</button><button type="button" data-secret-hide>收起</button></section>`;
  }else{
  dialog.innerHTML=`<section data-account-secrets><h2 id="dialog-title">账号交付信息</h2><p class="muted">最多显示5分钟；收起、离开页面或防护不可确认时清除。仅为本机测试库存。</p><dl>${result.kind==='claude-session'?`<dt>注册邮箱</dt><dd>${esc(result.email)}</dd><dt>Session Key</dt><dd class="secret-value">${esc(result.sessionKey)}</dd>`:''}<dt>${result.kind==='claude-session'?'其他登录信息（未交付）':'用户名'}</dt><dd>${esc(result.username)}</dd><dt>密码</dt><dd>${esc(result.password)}</dd>${result.auxEmail?`<dt>辅助邮箱</dt><dd>${esc(result.auxEmail)}</dd>`:''}${result.auxPassword?`<dt>辅助邮箱密码</dt><dd>${esc(result.auxPassword)}</dd>`:''}<dt>动态验证码</dt><dd><strong data-secret-code></strong> <span data-secret-left class="muted"></span></dd></dl><div class="actions"><button type="button" data-secret-refresh>刷新验证码</button><button type="button" data-secret-hide>收起</button></div></section>`;
  }
  dialog.querySelector('[data-secret-refresh]').onclick=()=>refresh(true);dialog.querySelector('[data-secret-hide]').onclick=()=>clear();
  drawCode(s,result.otp);s.nextPoll=performance.now()+2000;timer=setInterval(tick,250);tick();
 }
 function open(accountId){
  clear();const s={accountId,sequence:++sequence,abort:new AbortController()};current=s;
  dialog.innerHTML='<section data-account-secrets><h2 id="dialog-title">确认身份后查看</h2><p class="muted">请输入当前澄路账户密码。服务端会检查账号权益与本机防护；未开启或暂停防护时不可查看。</p><form><label><span>当前账户密码</span><input name="password" type="password" autocomplete="current-password" required maxlength="128"></label><div class="error" role="alert"></div><div class="actions"><button type="button" data-secret-hide>取消</button><button type="submit" class="primary">确认查看</button></div></form></section>';
  dialog.showModal();dialog.querySelector('[data-secret-hide]').onclick=()=>clear();
  dialog.querySelector('form').onsubmit=async e=>{
   e.preventDefault();const form=e.currentTarget,b=form.querySelector('[type=submit]');b.disabled=true;const started=performance.now();
   const body={accountId,password:form.password.value};form.password.value='';
   try{const pending=api('/accounts/reveal',body,{signal:s.abort.signal});body.password='';const result=await pending;
    if(!valid(s)){revoke(result);return}show(s,result,started);
   }catch(error){if(valid(s)){if(s.viewToken){clear('登录信息已收起：'+error.message);return}form.querySelector('.error').textContent=error.message;b.disabled=false}}
  };
 }
 dialog.addEventListener('close',()=>{if(!dialog.open&&current)clear()});
 dialog.addEventListener('cancel',()=>clear());
 document.addEventListener('visibilitychange',()=>{if(document.visibilityState!=='visible')clear()});
 window.addEventListener('pagehide',()=>clear());window.addEventListener('blur',()=>clear());
 window.addEventListener('chenglu-protection-unavailable',()=>clear('防护状态变化，登录信息已收起。'));
 return {open,clear};
}
