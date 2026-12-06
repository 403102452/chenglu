'use strict';
let deliveryLinks=[],deliveryWatchSerial=0;
async function deliveryLinksView(container,admin=false){
 deliveryLinks=await api(admin?'/admin/claude-links':'/accounts/claude-links');
 if(admin){const relay=await api('/admin/claude-mail-relay');container.innerHTML+=`<h3>邮件接入口</h3><p>${relay.enabled?'已启用签名接入口':'接入口已关闭'} · 尚未核验真实邮箱服务商</p><p class="muted">仅供本机可信收信程序投递，需先验证邮箱服务商及官方邮件来源；不能用 Session Key 生成官方链接。轮换或关闭密钥会撤销尚未交付的接入邮件链接。</p>${button('生成或轮换接入密钥','mail-relay-enable')}${relay.enabled?button('关闭接入口','mail-relay-disable'):''}`}
 container.innerHTML+=`<h3>Claude 邮件登录</h3><p class="muted">在绑定电脑开启防护，打开 Claude 输入注册邮箱并继续。真实邮件尚未接入时，可由管理员模拟收信；模拟不会登录 Claude。邮件链接不含 Session Key，交付一次后作废。</p>${table(['账号','状态','有效期','操作'],deliveryLinks.map(r=>[esc(r.label),esc(({requested:'等待邮件',ready:'链接已到达',opened:'已交付，登录未核实',expired:'已过期',revoked:'已撤销'})[r.state]||r.state),date(r.expiresAt),admin&&r.state==='requested'?button('模拟收到邮件','delivery-simulate',r.id)+button('交付真实邮件链接','delivery-supply',r.id):!admin&&r.state==='ready'?button('在本机打开登录链接','delivery-email-link',r.id):'']))}`;
}
function showOfficialHandoff(r){
 const d=$('#dialog');const u=new URL(r.url,location.origin);
 if(!(u.protocol==='https:'&&u.hostname==='claude.ai'&&!u.username&&!u.password&&!u.port)&&r.url!=='claude://claude.ai/new'&&r.url!=='/claude-login-simulation')throw new Error('跳转目标不符合限制');
 d.innerHTML=`<h2 id="dialog-title">从澄路前往 Claude</h2><p>${esc(r.notice)}</p><p>30 秒内点击下方入口，离开后自动清除。未安装桌面客户端时请使用网页入口。</p><a data-official-link href="${esc(r.url)}" rel="noreferrer noopener">${r.target==='desktop'?'打开 Claude 桌面客户端':r.simulated?'查看本机模拟结果':'打开 Claude 官方页面'}</a><div class="actions">${button('关闭','close-dialog')}</div>`;d.showModal();
 const cleanup=()=>{if(d.querySelector('[data-official-link]')){d.close();d.replaceChildren()}};
 clearTimeout(secretTimer);secretTimer=setTimeout(cleanup,30000);window.addEventListener('blur',cleanup,{once:true});window.addEventListener('chenglu-protection-unavailable',cleanup,{once:true});
}
async function deliveryAction(name,id){
 if(['mail-relay-enable','mail-relay-disable'].includes(name)){
  const enabled=name==='mail-relay-enable';
  modal(enabled?'启用或轮换邮件接入口':'关闭邮件接入口',[{name:'password',label:'澄路管理员密码',type:'password'}],d=>api('/admin/claude-mail-relay',{...d,enabled}),{note:'操作后旧接入密钥立即失效，尚未交付的接入链接撤销。不会连接邮箱、发送邮件或登录 Claude。',afterSubmit:r=>{
   if(!r.sharedSecret)return;
   const dialog=$('#dialog');dialog.innerHTML=`<h2 id="dialog-title">接入密钥仅显示这一次</h2><p>只交给你控制的收信程序。不要放到聊天、工单或公开页面。60 秒后或离开窗口时清除。</p><label>接入密钥<input data-relay-secret readonly autocomplete="off" value="${esc(r.sharedSecret)}"></label><p>协议 chenglu-mail-v1；仅本机 POST ${esc(r.path)}</p><div class="actions">${button('关闭','close-dialog')}</div>`;dialog.showModal();
   const clear=()=>{if(dialog.querySelector('[data-relay-secret]')){dialog.close();dialog.replaceChildren()}};clearTimeout(secretTimer);secretTimer=setTimeout(clear,60000);window.addEventListener('blur',clear,{once:true});
  }});return true;
 }
 name=({'delivery-stock':'claude-stock','delivery-vps':'new-vps','delivery-vps-export':'export-vps','delivery-open-web':'delivery-web','delivery-open-desktop':'delivery-desktop'})[name]||name;
 if(name==='delivery-stock-auto'){modal('添加 Claude 免费账号 · 自动邮件登录',[{name:'label',label:'账号名称'},{name:'email',label:'已注册的 Claude 邮箱',type:'email'},{name:'testOnly',label:'确认本人拥有此账号，已在官网登记注册成功并接通 Gmail 收信；当前为免费账号测试',type:'checkbox',required:true}],d=>api('/admin/inventory',{...d,kind:'claude-session',loginMode:'gmail_automatic'}),{note:'保存后分配到对应客户端授权。Gmail 凭据仅保留在后台，不需要填写 Session Key；官方额外验证需本人处理。'});return true}
 if(name==='delivery-rotate'){modal('更新已分配 Session Key',[{name:'password',label:'澄路管理员密码',type:'password'},{name:'sessionKey',label:'新的 Session Key',type:'password'}],d=>api('/admin/claude-credentials',{accountId:id,...d}),{note:'请先在 Claude 官方端撤销旧会话。保存后旧交付查看会话与未使用链接失效。'});return true}
 if(name==='device-transfer'){modal('审核换机',[{name:'installation',label:'新电脑安装标识（由新电脑澄路提供）'},{name:'reason',label:'工单与审核原因'},{name:'password',label:'澄路管理员密码',type:'password'}],d=>api('/admin/device-transfer',{licenseId:id,...d}),{note:'撤销旧设备凭据并允许指定新电脑激活。旧设备不能用原安装标识重新绑定。'});return true}
 if(name==='claude-stock'){
  modal('添加 Claude 交付账号',[{name:'label',label:'账号名称'},{name:'email',label:'Claude 注册邮箱',type:'email'},{name:'sessionKey',label:'Session Key',type:'password'},{name:'inviteEnabled',label:'此账号支持团队邀请（邮件链接仍需本次等待收取）',type:'checkbox',required:false},{name:'testOnly',label:'确认在本机验证环境保存；当前不代表第三方权益已核实',type:'checkbox',required:true}],d=>api('/admin/inventory',{...d,kind:'claude-session'}),{note:'付款后由管理员手动分配，只交付邮箱与 Session Key，不保存邮箱密码。Session Key 无法直接兑换官方魔术链接。'});return true;
 }
 if(name==='delivery-request'){
  modal('等待邮件并自动打开',[{name:'password',label:'澄路账户密码',type:'password'}],d=>api('/accounts/claude-watch',{accountId:id,...d}),{label:'开始等待',note:'授权本次 5 分钟内收到登录邮件后自动打开。请在 Claude 官方登录页输入交付邮箱并继续。模拟模式只打开本机结果页。',afterSubmit:startDeliveryWatch});return true
 }
 if(name==='delivery-simulate'){modal('模拟收到 Claude 邮件',[{name:'confirmTest',label:'确认仅模拟收信，不发送邮件或登录 Claude',type:'checkbox',required:true}],d=>api('/admin/claude-links/simulate',{id,...d}));return true}
 if(name==='delivery-supply'){
  modal('交付 Claude 官方邮件链接',[{name:'url',label:'官方邮件里的登录链接',type:'password'},{name:'validMinutes',label:'剩余有效分钟（最多10）',type:'number',min:1,value:5},{name:'password',label:'澄路管理员密码',type:'password'},{name:'fromOfficialEmail',label:'确认来自此账号的官方登录邮件，且有效期不超过邮件注明时间',type:'checkbox',required:true}],d=>api('/admin/claude-links',{id,...d}),{note:'必须是 https://claude.ai 的官方链接。不要粘贴 Session Key；拒绝其他域名。'});return true;
 }
 if(['delivery-web','delivery-desktop','delivery-email-link'].includes(name)){
  const target=name.slice('delivery-'.length),link=target==='email-link'?deliveryLinks.find(r=>r.id===id):null;
  modal('验证防护并前往 Claude',[{name:'password',label:'澄路账户密码',type:'password'}],d=>api('/accounts/claude-open',{...d,target,accountId:link?.accountId||id,...(link?{id}:{})}),{label:'验证并准备跳转',note:'检查当前设备绑定、账号权益和系统防护。打开官方入口不代表已登录。',afterSubmit:showOfficialHandoff});return true;
 }
 if(name==='new-vps'){
  modal('准备自己的 VPS 出口',[{name:'name',label:'出口名称'},{name:'ip',label:'已购买 VPS 的固定公网 IPv4'},{name:'port',label:'代理服务端口',type:'number',min:1024,value:8388},{name:'confirmOwned',label:'确认该服务器归我管理',type:'checkbox',required:true},{name:'testOnly',label:'确认仅生成部署资料，尚未安装服务器',type:'checkbox',required:true}],d=>api('/admin/vps',d),{note:'生成随机密钥、Shadowsocks 2022 服务配置与部署脚本，并建立专属出口库存；不会购买或连接 VPS。'});return true;
 }
 if(name==='export-vps'){
  modal('导出 VPS 部署资料',[{name:'password',label:'澄路管理员密码',type:'password'}],d=>api('/admin/vps/export',{id,...d}),{note:'资料包含节点密钥，保存到私有目录，仅上传自己的服务器。',afterSubmit:r=>{
   const text=JSON.stringify(r.files,null,2),base64=btoa(unescape(encodeURIComponent(text)));
   if(window.webkit?.messageHandlers?.chengluBusiness)window.webkit.messageHandlers.chengluBusiness.postMessage({type:'saveAttachment',data:{name:'chenglu-vps-files.json',mime:'application/json',base64}});
   else{const url=URL.createObjectURL(new Blob([text],{type:'application/json'})),a=document.createElement('a');a.href=url;a.download='chenglu-vps-files.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000)}
   toast('部署文件集合已准备。使用配套解包脚本生成4个文件；尚未安装 VPS。');
  }});return true;
 }
 return false;
}

const deliveryView=deliveryLinksView;

async function startDeliveryWatch(w){
 const serial=++deliveryWatchSerial;toast('正在等待登录邮件，最长 5 分钟；模拟收信请在管理员页面操作。');
 const poll=async()=>{
  if(serial!==deliveryWatchSerial)return;
  try{
   const r=await api('/accounts/claude-poll',{watchToken:w.watchToken});if(serial!==deliveryWatchSerial)return;
   if(r.state==='waiting'){setTimeout(poll,2000);return}
   deliveryWatchSerial++;
   if(r.simulated){showOfficialHandoff(r);return}
   if(window.webkit?.messageHandlers?.chengluBusiness){window.webkit.messageHandlers.chengluBusiness.postMessage({type:'openClaude',data:{url:r.url}});toast('已请求在本机打开 Claude，登录结果请以官方页面为准。')}
   else showOfficialHandoff(r);
  }catch(error){if(serial===deliveryWatchSerial){deliveryWatchSerial++;toast(error.message)}}
 };await poll();
}
window.addEventListener('chenglu-protection-unavailable',()=>{deliveryWatchSerial++});
