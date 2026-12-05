// Shared storefront navigation, pending checkout and existing operational portal.
const oldNewOrder=newOrder;
newOrder=function(){return `<section class="panel"><h2>选择商品与套餐</h2><p>全套、单独软件、Claude 与 ChatGPT 成品账号，价格和权益在商城查看。</p><div class="actions"><a class="button primary" href="/#/shop">前往商城选购</a><button class="portal-button" data-shop-action="custom">提交其他购买需求</button></div></section>`;};
P.addEventListener('click',e=>{const b=e.target.closest('[data-shop-action]');if(!b)return;if(b.dataset.shopAction==='return-login'){authMode='login';renderAuth();}if(b.dataset.shopAction==='custom'){document.querySelector('#workspace').innerHTML=oldNewOrder();}if(b.dataset.shopAction==='forgot'){authMode='reset';renderAuth();}});
let checkoutPrompted=false;
const renderBeforeShop=render;
let renewalLandingHandled=false;
render=function(){
 renderBeforeShop();
 const params=new URLSearchParams(location.search);
 if(!adminMode&&user&&!renewalLandingHandled&&params.get('renew')==='1'){
  renewalLandingHandled=true;
  const orderId=params.get('order'),order=data.orders.find(o=>o.id===orderId);
  params.delete('renew');history.replaceState(null,'',location.pathname+(params.size?'?'+params.toString():''));
  if(!order){notify('未找到本机绑定订单，请在我的订单中核对后申请续费。');return;}
  if(!['delivered','completed'].includes(order.status)||(order.components||[]).some(c=>c.state!=='active')){
   notify('当前订单尚未交付或权益正在退款，暂不能从此入口续费。请查看订单状态或联系售后。');return;
  }
  actionForm(order.id,'renew');return;
 }
 if(!adminMode&&user&&!checkoutPrompted&&params.get('checkout')==='1'){checkoutPrompted=true;pendingCheckout();}
};
async function pendingCheckout(){let draft;try{draft=JSON.parse(sessionStorage.getItem('chenglu-checkout')||'null');}catch{}if(!draft)return;try{const res=await fetch('/api/storefront');if(!res.ok)throw Error('无法读取商品目录');const catalog=(await res.json()).catalog;let match;for(const g of catalog.items)for(const v of g.variants)if(v.id===draft.sku)match={g,v};if(!match)throw Error('套餐不存在，请重新选购');const quantity=Number(draft.quantity||1);modal('确认购买方案',`<h3>${esc(match.g.name)} · ${esc(match.v.label)}</h3><div class="amount">${money(match.v.price_cents*quantity)}</div><p>${esc(match.g.description)}</p><p>数量：${quantity}。库存、交付与售后方案待商家确认。提交订单不会扣费。</p><form data-form="store-checkout"><div class="form-error" role="alert"></div><button class="portal-button primary" type="submit">确认提交订单</button></form>`);const f=M.querySelector('form');f.addEventListener('submit',async e=>{e.preventDefault();e.stopImmediatePropagation();const b=f.querySelector('button');b.disabled=true;try{f.dataset.requestKey ||= crypto.randomUUID();const out=await api('/api/checkout',{sku:draft.sku,catalog_revision:catalog.revision,quantity,notes:draft.notes||'',renewal_of:draft.renewal_of||'',request_key:f.dataset.requestKey});sessionStorage.removeItem('chenglu-checkout');currentOrder=out.id;view='orders';M.close();history.replaceState(null,'','/account.html?order='+out.id);await refresh();notify('订单已提交');}catch(error){f.querySelector('.form-error').textContent=error.message;b.disabled=false;}});}catch(err){notify(err.message);}}

// Password visibility is local UI state; it never sends the field anywhere.
const originalAuthWithShop=renderAuth;
renderAuth=function(){originalAuthWithShop();const field=P.querySelector('input[name="password"]');if(!field)return;field.setAttribute('aria-label',authMode==='reset'?'新密码':'密码');field.autocomplete=authMode!=='login'?'new-password':'current-password';const wrap=document.createElement('div');wrap.className='password-input';field.before(wrap);wrap.append(field);const toggle=document.createElement('button');toggle.type='button';toggle.className='password-toggle';toggle.textContent='显示';toggle.setAttribute('aria-label','显示密码');wrap.append(toggle);toggle.addEventListener('click',()=>{const show=field.type==='password';field.type=show?'text':'password';toggle.textContent=show?'隐藏':'显示';toggle.setAttribute('aria-label',show?'隐藏密码':'显示密码');});requestAnimationFrame(()=>window.scrollTo({top:0,behavior:'instant'}));};
