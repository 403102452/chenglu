let integrationData={payments:[],channels:[],manual_channels:[],integrations:{}};
const refreshWithOps=refresh;
refresh=async function(...refreshArgs){
 if(user&&(!adminMode||user.role==='admin')){
  const values=await Promise.all((adminMode?['/api/admin/integrations','/api/admin/payments']:['/api/payments']).map(path=>api(path)));
  integrationData=Object.assign({},...values);
 }
 return await refreshWithOps(...refreshArgs);
};
const channelName={wechat:'微信支付',alipay:'支付宝',mail:'域名邮箱',auth_mail:'网站验证邮件',pickup:'邮件取件器'};
function mailConnectionPanel(){
 if(integrationData.integrations?.mail?.provider!=='cloudflare')return '';
 const r=integrationData.mail_check;
 return `<section class="panel"><div class="panel-heading"><h2>收信连接检查</h2>${button('检查收信连接','data-mail-connection-check="1"','primary')}</div><p>检查 Cloudflare 激活与转发、Gmail 程序登录和发件人配置。本次不会发送或读取验证码。</p>${r?`<p role="status">${r.stale?'上次结果已超过五分钟，请重新检查。':'最近检查：'+esc(new Date(r.checked_at*1000).toLocaleString())} · ${r.connection_ready?'连接已通过，仍需真实邮件验收':'尚有待接通项'}</p>${r.checks.map(x=>`<div class="renewal-record"><strong>${esc(x.name)} · ${esc({passed:'通过',pending:'待接通',failed:'未通过'}[x.state]||x.state)}</strong><p>${esc(x.message)}</p></div>`).join('')}`:'<p class="portal-empty">尚未检查，或配置已变化。点击按钮读取当前连接状态。</p>'}</section>`;
}
function freeScreeningPanel(){
 const r=integrationData.free_ip_screening;if(!r)return '';
 return `<section class="panel"><h2>免费线路检测</h2><p role="status">${r.configured?'数据可用，已启用免费基础筛查':'数据尚未就绪或已过期，暂待复检'}</p><p>网络归属 + 公开风险名单；无需注册检测服务或购买查询额度。客户端仍需完成线路连通性、DNS 和 IPv6 检查。</p>${r.updatedAt?`<p>最近更新：${esc(new Date(r.updatedAt*1000).toLocaleString())} · 有效至：${esc(new Date(r.expiresAt*1000).toLocaleString())}</p><p>归属记录 ${esc(r.rangeCount)} 条 · 风险地址 ${esc(r.listCount)} 条</p>`:''}${r.lastError?`<p>${esc(r.lastError)}</p>`:''}<p class="muted">服务每小时检查更新，每六小时刷新；数据超过 72 小时停止签发通过结果。名单未命中不代表 Claude 保证可用。</p></section>`;
}
function integrationsView(){
 const channels=integrationData.manual_channels||[];
 return `<div class="info-banner">这里查看邮箱和收款是否准备好。域名解析、脚本和服务端配置由技术维护完成，你无需运行命令或填写代码。</div>${mailConnectionPanel()}${freeScreeningPanel()}
 <section class="panel"><h2>个人收款码 · 人工核实</h2><p>${channels.length?'已配置：'+channels.map(c=>channelName[c]).join('、'):'等待提供微信或支付宝个人收款码图片。'}</p><p>收款方：${esc(integrationData.payee_name||'待填写')}</p><p>客户扫码付款后提交凭据，你在「充值与账务」核实真实到账，再确认入账。后续开通商户接口后可切换自动入账。</p></section>
 <section class="panel"><h2>域名收信服务</h2><p>${integrationData.integrations?.mail?.configured?'配置项齐备，待确认真实收信。':'服务账号及域名接入待完成，技术维护将协助办理。'}</p><p>${esc(integrationData.integrations?.mail?.domain||'域名待配置')} · ${integrationData.integrations?.mail?.provider==='cloudflare'?'Cloudflare 免费转发，接收邮箱：'+esc(integrationData.integrations.mail.forward_to):'独立邮箱服务'}。路由配置齐备后，还需验证实际收信。</p></section>
 <section class="panel"><h2>注册与客户登录取件</h2><p>${integrationData.integrations?.pickup?.configured?'程序收信配置已齐备，待验证新邮件读取。':'程序收信权限或官方发件地址尚未配置，取件器暂不可用。'}</p><p>按商品账号的原始收件地址读取新验证码；不将 Gmail 收件箱或密码交给客户。</p><p>后台自动邮件验证：${integrationData.integrations?.pickup?.customer_login_enabled?'功能已开启；仍需为各账号实际验收并启用邮件登录。':'尚未开启。'} 在「账号供给 → 准备登录资料」为已验收账号开启，客户在澄路客户端点击一键登录，不展示取件器或验证码。</p></section><section class="panel"><h2>网站注册与密码找回</h2><p>${authOptions.registration_available?(authOptions.registration_requires_code?'已启用邮箱验证码注册。':'已启用邮箱账号与密码注册，无需网站发信。'):'注册暂不可用，请检查当前配置。'}</p><p>${authOptions.reset_available?'客户可通过验证邮件找回密码。':'邮件找回暂未启用，忘记密码时由客服核验身份后协助处理。'} 网站发信与商品账号的验证码收信分别配置，不影响已接通的取件链路。</p></section>
 <section class="panel"><h2>会员人工审核在哪里</h2><p>进入「账号供给」，找到「已注册，待充值会员」的账号，点击「审核会员权益」。你完成官方会员充值后，在表单填写有效期与验收依据，审核通过后进入可用库存，再分配给已付款订单。</p></section>
 <details class="panel"><summary>技术接入详情（由维护人员处理）</summary>${Object.entries(integrationData.integrations||{}).map(([key,r])=>`<div class="renewal-record"><strong>${channelName[key]||esc(key)}</strong><p>${r.configured?'配置项已齐备，待真实联调':'待补充配置'}${key!=='mail'?` · ${r.enabled?'已开启':'未开启'}`:''}</p>${r.missing.length?`<small>缺少：${r.missing.map(esc).join('、')}</small>`:''}</div>`).join('')}<p>配置齐备不等于实际收信或支付已经验证。</p></details>`;
}
function onlinePaymentsTable(admin=false){return (integrationData.payments||[]).length?`<div class="table-wrap"><table class="portal-table"><thead><tr><th>充值单</th><th>渠道 / 金额</th><th>状态</th><th>操作</th></tr></thead><tbody>${integrationData.payments.map(p=>`<tr><td>${esc(p.id)}${admin?`<small>${esc(p.email)}</small>`:''}</td><td>${channelName[p.provider]} · ${money(p.amount_cents)}</td><td>${esc({creating:'正在创建',pending:'待支付',paid:'已到账',unknown:'结果待核对',closed:'渠道已关闭'}[p.status]||p.status)}</td><td>${admin?esc(p.provider_reference||'等待渠道确认'):button('查看 / 查询',`data-payment="${p.id}"`)}</td></tr>`).join('')}</tbody></table></div>`:'<p class="portal-empty">暂无在线充值单。</p>';}
document.addEventListener('click',async e=>{const b=e.target.closest('[data-mail-connection-check]');if(!b||b.disabled)return;b.disabled=true;b.textContent='正在检查收信连接…';try{const r=await api('/api/admin/mail/check',{});integrationData.mail_check=r.mail_check;await refresh();notify(r.mail_check.connection_ready?'连接检查通过，待真实邮件验收':'检查完成，请查看待接通项目');}catch(error){notify(error.message);}finally{if(b.isConnected){b.disabled=false;b.textContent='检查收信连接';}}});
const walletBeforeOnline=walletView;
walletView=function(){if(!(integrationData.channels||[]).length&&!(integrationData.manual_channels||[]).length&&!(integrationData.payments||[]).length)return walletBeforeOnline();return `<section class="panel"><h2>扫码充值</h2><p class="panel-subtitle">${(integrationData.channels||[]).length?'商户扫码支付经渠道确认后自动入账；个人收款码付款须由商家核实。':'扫码付款后，请在下方提交充值凭据，商家核实到账后记入站内余额。'}</p><div class="form-actions">${(integrationData.channels||[]).map(c=>button(channelName[c]+'充值',`data-payment-create="${c}"`,'primary')).join('')||''}</div>${(integrationData.manual_channels||[]).length?`<details open><summary>查看收款码（人工核实）</summary><p>收款方：${esc(integrationData.payee_name||'请向商家核实')}。核对收款人后付款，再在下方提交充值凭据。</p><div class="payment-codes">${integrationData.manual_channels.map(c=>`<figure><img src="/api/payments/manual/${c}" alt="${channelName[c]}商家收款码"><figcaption>${channelName[c]} · 人工核实</figcaption></figure>`).join('')}</div></details>`:''}${(integrationData.channels||[]).length||(integrationData.payments||[]).length?onlinePaymentsTable():''}</section>`+walletBeforeOnline();};
const financeBeforeOnline=financeView;
financeView=function(){return `<section class="panel"><h2>商户自动支付记录</h2><p class="panel-subtitle">仅验签及金额校验通过的通知或查单结果可以自动入账。下方保留人工收款核实流程。</p>${onlinePaymentsTable(true)}</section>`+financeBeforeOnline();};
// One cashier at a time; never create another payment while reconciling this one.
let paymentWatch=null;
function stopPaymentWatch(){
 if(!paymentWatch)return;
 clearTimeout(paymentWatch.poll);clearInterval(paymentWatch.clock);paymentWatch=null;
}
function activePayment(w){return paymentWatch===w&&M.open&&!!M.querySelector('[data-payment-cashier="'+w.p.id+'"]');}
function cashierRemaining(w){return w.p.expires_at==null?null:Math.max(0,Math.ceil(w.p.expires_at-w.p.server_time-(performance.now()-w.received)/1000));}
function tickPayment(w){
 if(!activePayment(w)){if(paymentWatch===w)stopPaymentWatch();return;}
 const left=cashierRemaining(w),label=M.querySelector('[data-payment-countdown]');
 if(label)label.textContent=left===null?'请扫码付款':left>0?'二维码有效期：'+String(Math.floor(left/60)).padStart(2,'0')+':'+String(left%60).padStart(2,'0'):'二维码展示已到期，请查询原订单结果；已付款请勿重复支付。';
 const qr=M.querySelector('[data-payment-qr]');if(qr&&left===0)qr.hidden=true;
}
async function checkCashier(w){
 if(!activePayment(w)||w.busy)return;
 w.busy=true;clearTimeout(w.poll);
 const b=M.querySelector('[data-payment-check]'),status=M.querySelector('[data-payment-feedback]');
 if(b)b.disabled=true;if(status)status.textContent='正在确认付款结果…';
 try{
  const r=await api('/api/payments/check',{id:w.p.id});
  if(!activePayment(w))return;
  w.p=r.payment;w.received=performance.now();
  if(['paid','closed'].includes(w.p.status)){
   paymentModal(w.p);
   try{await refresh();}catch{notify('付款状态已确认，余额显示刷新失败，请稍后刷新。');}
   return;
  }
  if(status)status.textContent=w.p.status==='pending'?'等待付款确认；到账后会自动更新余额。':'渠道结果待核对，请勿重复付款。';
  tickPayment(w);
 }catch(err){if(activePayment(w)&&status)status.textContent=err.message+' 可稍后再次查询，勿重复付款。';}
 finally{
  w.busy=false;if(b?.isConnected)b.disabled=false;
  if(activePayment(w)){
   const left=cashierRemaining(w);
   if(left!==0)w.poll=setTimeout(()=>pollPayment(w),5000);
   else if(status)status.textContent+=' 自动查询已暂停，可点击下方查询原订单。';
  }
 }
}
function pollPayment(w){
 if(!activePayment(w)){if(paymentWatch===w)stopPaymentWatch();return;}
 if(document.hidden){w.poll=setTimeout(()=>pollPayment(w),5000);return;}
 checkCashier(w);
}
function paymentModal(p){
 stopPaymentWatch();
 const terminal=['paid','closed'].includes(p.status);
 modal(channelName[p.provider]+'扫码充值',`<section data-payment-cashier="${esc(p.id)}"><div class="amount">${money(p.amount_cents)}</div>${p.status==='pending'?`<p data-payment-countdown></p><img data-payment-qr class="checkout-qr" width="240" height="240" src="/api/payments/${encodeURIComponent(p.id)}/qr" alt="本笔充值付款二维码" ${p.qr_expired?'hidden':''}><p>请用${channelName[p.provider]}扫码并核对商家和金额，付款成功后自动入账。</p>`:p.status==='paid'?'<p role="status">款项已确认并计入站内余额。</p>':p.status==='closed'?'<p role="status">支付渠道已关闭此订单，不能继续付款。</p>':'<p>渠道结果尚未确认。请查询原订单，避免重复付款；若持续未确认，请联系商家。</p>'}<div class="data-label">购买物品</div><p>澄路账户充值</p><div class="data-label">商户订单号</div><p style="overflow-wrap:anywhere">${esc(p.id)}</p><div class="data-label">创建时间</div><p>${date(p.created_at)}</p>${terminal?'':`<p data-payment-feedback role="status" aria-live="polite">正在等待付款确认…</p><div class="form-actions">${button('查询付款结果',`data-payment-check="${p.id}"`,'primary')}</div>`}</section>`);
 if(terminal)return;
 const w={p,received:performance.now(),busy:false};paymentWatch=w;
 const qr=M.querySelector('[data-payment-qr]');
 if(qr)qr.addEventListener('error',()=>{if(activePayment(w)&&cashierRemaining(w)!==0){const status=M.querySelector('[data-payment-feedback]');if(status)status.textContent='二维码加载失败，请关闭并重新打开原充值单。';}});
 tickPayment(w);w.clock=setInterval(()=>tickPayment(w),1000);w.poll=setTimeout(()=>pollPayment(w),5000);
}
M.addEventListener('close',stopPaymentWatch);
function downloadJson(name,data){const url=URL.createObjectURL(new Blob([JSON.stringify(data,null,2)],{type:'application/json'}));const link=document.createElement('a');link.href=url;link.download=name;link.click();setTimeout(()=>URL.revokeObjectURL(url),1000);}
document.addEventListener('click',async e=>{const b=e.target.closest('button');if(!b)return;try{
 if(b.dataset.registrationExport){b.disabled=true;const result=await api('/api/admin/registration/export',{batch_id:b.dataset.registrationExport});downloadJson('注册任务-'+b.dataset.registrationExport+'.json',result);notify(`已导出 ${result.jobs.length} 个待注册任务`);}
 if(b.dataset.registrationImport)modal('导入官方注册结果',form('integration-import','<p>导入独立环境生成的结果文件，可包含注册 IP、带时区的注册时间及加密保管的会话凭据和取件链接。注册成功仍进入「待充值会员」。</p><label class="field">结果 JSON 文件<input type="file" name="report" accept=".json,application/json" required></label><label class="field">当前澄路管理员密码（文件含凭据时必填）<input type="password" name="password" autocomplete="off" maxlength="128"></label><label class="switch-field"><input type="checkbox" name="credentials_confirmed">已核对凭据归属与使用授权</label>','导入结果'));
 if(b.dataset.paymentCreate)modal(channelName[b.dataset.paymentCreate]+'充值',form('integration-payment',field('amount','充值金额（元）','number'),'生成付款二维码',`data-provider="${b.dataset.paymentCreate}"`));
 if(b.dataset.payment){const p=integrationData.payments.find(p=>p.id===b.dataset.payment);if(p)paymentModal(p);}
 if(b.dataset.paymentCheck&&paymentWatch?.p.id===b.dataset.paymentCheck)await checkCashier(paymentWatch);
}catch(err){notify(err.message);}finally{b.disabled=false;}});
document.addEventListener('submit',async e=>{const f=e.target.closest('form');if(!f||!f.dataset.form?.startsWith('integration-'))return;e.preventDefault();if(f.dataset.busy)return;f.dataset.busy='1';const submit=f.querySelector('[type="submit"]');submit.disabled=true;try{
 if(f.dataset.form==='integration-import'){const file=f.elements.report.files[0];if(!file||file.size>30000)throw Error('结果文件应不超过 30 KB，可分批导入。');const d=JSON.parse(await file.text());d.password=f.elements.password.value;d.credentials_confirmed=f.elements.credentials_confirmed.checked;f.elements.password.value='';f.elements.report.value='';let r;try{r=await api('/api/admin/registration/import',d);}finally{d.password='';d.results=[];}M.close();await refresh();notify(`已导入 ${r.imported} 条结果`);}
 if(f.dataset.form==='integration-payment'){f.dataset.requestKey ||= crypto.randomUUID();const n=Number(new FormData(f).get('amount'));if(!Number.isFinite(n)||n<=0)throw Error('请输入有效金额');const r=await api('/api/payments/create',{provider:f.dataset.provider,amount_cents:Math.round(n*100),request_key:f.dataset.requestKey});await refresh();paymentModal(r.payment);}
}catch(err){f.querySelector('.form-error').textContent=err.message;}finally{delete f.dataset.busy;if(submit.isConnected)submit.disabled=false;}});
