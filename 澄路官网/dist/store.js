// 将展示层接入后台配置与真实订单入口；静态打开仍可浏览。
(async()=>{
 try{
  const response=await fetch('/api/products');if(!response.ok)throw Error('offline');const live=await response.json();
  Object.assign(config,live.settings);
  const merged=live.products.map(p=>{const base=products.find(v=>v.id===p.id);return base?{...base,...p,by:p.brand}:null;}).filter(Boolean);
  products.splice(0,products.length,...merged);
  selected=selected.filter(id=>products.some(p=>p.id===id));persist();render();
  document.querySelector('[data-filter="all"] span').textContent=products.length;
  document.querySelectorAll('.satellite[data-product]').forEach(b=>{b.disabled=!products.some(p=>p.id===b.dataset.product);});
  const originalInquiry=actions.list;
  actions.list=()=>{originalInquiry();if(selected.length){const a=document.createElement('a');a.className='button primary';a.href='/account.html?new=1';a.textContent='提交购买需求';document.querySelector('#modal-content .actions').prepend(a);}};
  actions.contact=()=>show(`<h2 id="modal-title">联系澄路</h2><p>选购建议、订单进度或使用问题，都可以通过站内工单与我们沟通。</p><div class="actions"><a class="button primary" href="/account.html">进入客户中心咨询</a>${safeUrl(config.contactUrl)?`<a class="button secondary" href="${escapeHtml(safeUrl(config.contactUrl))}" target="_blank" rel="noopener noreferrer">${escapeHtml(config.contactLabel||'其他咨询渠道')}</a>`:''}</div>`);
  actions.privacy=()=>show('<h2 id="modal-title">隐私说明</h2><p>咨询清单与未提交的需求保存在当前浏览器。注册、提交需求或工单后，服务器会保存账号邮箱、密码校验摘要、订单与工单内容。充值与购买还会保存金额、付款参考、核实结果、余额流水和退款记录；交付后保存对应账号邮箱、有效期及续费记录。</p><p>登录使用 HttpOnly 会话 Cookie。本站不接入第三方统计，不收集支付密码；商家为交付而录入的平台与邮箱登录资料会加密保存，仅向对应客户在确认身份后短暂展示。请勿在需求、付款参考或工单中填写密钥和敏感凭据。</p><p>你可以清除浏览器本地清单。若需要更正或删除服务端个人资料，请通过工单联系管理员；涉及尚未完成的订单和必要的交易记录，将先核实处理范围。</p><p>访问第三方产品官网或外部咨询渠道时，适用目标网站的隐私规则。</p>');
  actions.terms=()=>show('<h2 id="modal-title">服务说明</h2><p>澄路提供产品咨询、方案确认、收款核实、交付与售后处理。商品列表不展示价格，每笔订单的具体权益、金额、使用期限、交付周期与退款条件由商家在方案中写明，客户确认后再付款。</p><p>充值的实际款项进入商家指定收款账户，核实后记入站内余额。提交付款参考不等于到账。余额支付的订单退款退回站内余额；余额退款须另行申请，由商家完成实际退款。通过外部渠道付款的订单，退款须在对应渠道实际完成后记录。</p><p>域名邮箱、AI 平台账号和付费订阅是不同项目。方案应写清交付内容、邮箱恢复权、账号归属、适用地区、期限与售后方式。客户端当前范围和下载状态请查看客户端说明。</p><p>澄路为独立服务品牌，与 Anthropic、OpenAI、Google、Meta 无隶属关系。相关名称和商标归各自权利人所有。</p>');
 }catch{const n=document.createElement('div');n.className='info-banner';n.textContent='当前为静态预览，启动本地服务后即可使用账号、订单与后台功能。';document.querySelector('#products').prepend(n);}
})();
