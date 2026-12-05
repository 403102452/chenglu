// Official login entry and admin-only registration mailbox tool.
let registrationCodeTimer,registrationCodeGeneration=0;
function clearRegistrationCode(){clearTimeout(registrationCodeTimer);registrationCodeGeneration++;const panel=document.querySelector('[data-registration-code-result]');if(panel)panel.replaceChildren();const password=M.querySelector('input[type="password"]');if(password)password.value='';}
M.addEventListener('close',clearRegistrationCode);
window.addEventListener('pagehide',clearRegistrationCode);
document.addEventListener('visibilitychange',()=>{if(document.hidden)clearRegistrationCode();});
document.addEventListener('click',async e=>{const b=e.target.closest('button');if(!b)return;try{
 if(b.dataset.accountLogin){b.disabled=true;const result=await api('/api/ops/accounts/login',{id:b.dataset.accountLogin});const allowed=['https://claude.ai/','https://chatgpt.com/auth/login','https://accounts.google.com/','https://muse.ai/'];if(!allowed.includes(result.login_url))throw Error('登录入口未通过验证');modal('登录已分配账号',`<p>请使用邮箱 <strong>${esc(result.email)}</strong> 登录对应平台。</p><p>${esc(result.note)}</p><a class="portal-button primary" href="${esc(result.login_url)}" target="_blank" rel="noopener noreferrer">打开官方登录页</a>`);}
 if(b.dataset.registrationCode){clearRegistrationCode();modal('注册取件器',form('access-registration-code','<p>仅读取这个待注册邮箱最近五分钟内的验证码，不读取其他客户邮件。已分配账号不能通过这里取件。</p>'+field('password','当前澄路管理员密码','password'),'读取注册验证码',`data-id="${esc(b.dataset.registrationCode)}"`)+'<div data-registration-code-result role="status"></div>');}
}catch(err){notify(err.message);}finally{b.disabled=false;}});
document.addEventListener('submit',async e=>{const f=e.target.closest('form[data-form="access-registration-code"]');if(!f)return;e.preventDefault();if(f.dataset.busy)return;f.dataset.busy='1';const b=f.querySelector('[type="submit"]');b.disabled=true;const password=f.elements.password.value;f.elements.password.value='';const generation=++registrationCodeGeneration;try{
 const result=await api('/api/admin/registration/code',{id:f.dataset.id,password});if(generation!==registrationCodeGeneration||!M.open||document.hidden)return;
 const panel=M.querySelector('[data-registration-code-result]');if(!panel)return;
 if(result.code){if(!/^\d{6}$/.test(result.code))throw Error('验证码格式无效');const ms=Math.max(0,Math.min(60000,(result.display_until-result.server_time)*1000));panel.innerHTML=`<p>注册验证码：<strong>${esc(result.code)}</strong></p><p>仅短暂展示，实际有效期以注册平台为准。</p>`;registrationCodeTimer=setTimeout(clearRegistrationCode,ms);}
 else if(result.login_url){const u=new URL(result.login_url);if(u.protocol!=='https:'||u.hostname!=='claude.ai'||u.username||u.password||u.port||!['/magic-link','/login','/auth/verify','/auth/callback'].includes(u.pathname)||!(u.search||u.hash))throw Error('邮件登录链接未通过验证');panel.innerHTML='<p>收到 Claude 官方邮件登录链接。仅用于当前账号，打开后仍须完成官方验证。</p>';const link=document.createElement('a');link.href=u.href;link.target='_blank';link.rel='noopener noreferrer';link.className='portal-button primary';link.textContent='打开本次邮件登录链接';panel.append(link);registrationCodeTimer=setTimeout(clearRegistrationCode,Math.max(0,Math.min(60000,(result.display_until-result.server_time)*1000)));}
 else panel.textContent=result.note||'暂未收到新验证码';
}catch(err){if(f.isConnected)f.querySelector('.form-error').textContent=err.message;}finally{delete f.dataset.busy;b.disabled=false;}});


// Customers trigger native login; they never see mailbox codes, links or credentials.
document.addEventListener('click',async e=>{const b=e.target.closest('[data-account-launch]');if(!b)return;b.disabled=true;try{
 const bridge=window.webkit?.messageHandlers?.chengluAccountLogin;
 if(!bridge){modal('在澄路客户端使用','<p>请打开澄路客户端，在「我的账号」点击一键登录。</p>');return;}
 bridge.postMessage({account_id:b.dataset.accountLaunch});
 notify('正在准备登录，请在客户端窗口中查看进度');
}catch{notify('暂时无法启动账号，请稍后重试或联系商家');}finally{b.disabled=false;}});
