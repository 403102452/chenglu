/* Existing management surfaces, backed by the same catalogue used at checkout. */
let storefrontAdmin=null,storefrontEdit=null;
const refreshBeforeStorefrontAdmin=refresh;
refresh=async function(...refreshArgs){if(user&&adminMode&&user.role==='admin')storefrontAdmin=await api('/api/admin/storefront');return await refreshBeforeStorefrontAdmin(...refreshArgs);};
productManagement=function(){
 if(!storefrontAdmin)return '<section class="panel">正在读取商品配置…</section>';
 return `<div class="info-banner">这里修改的名称、介绍、售价和上下架状态会同步到前台。新订单按保存后的售价生成；已有订单保留成交快照。参考站库存数字不作为澄路库存。</div><div class="product-admin-grid">${storefrontAdmin.catalog.items.map(g=>`<section class="panel"><div class="panel-heading"><h2>${esc(g.name)}</h2><span class="status">${g.visible&&g.product_active?'前台展示':'已隐藏'}</span></div><p>${esc(g.description)}</p><div class="table-wrap"><table class="portal-table"><thead><tr><th>套餐</th><th>售价</th><th>下单状态</th></tr></thead><tbody>${g.variants.map(v=>`<tr><td>${esc(v.label)}</td><td>${money(v.price_cents)}</td><td>${v.available?'可提交订单':'暂停下单'}</td></tr>`).join('')}</tbody></table></div><div class="form-actions">${button('编辑前台商品',`data-storefront-group="${esc(g.id)}"`)}</div></section>`).join('')}</div>`;
};
const settingsBeforeStorefront=settings;
settings=function(){return settingsBeforeStorefront()+`<section class="panel"><h2>前台内容</h2><p>首页标题、介绍、商城说明、公告和常见问题。保存后前台自动读取；编辑中的窗口不会被刷新打断。</p><div class="form-actions">${button('编辑首页与公告','data-storefront-content')}${button('编辑常见问题','data-storefront-faq')}<a class="portal-button" href="/#/" target="_blank" rel="noopener">查看前台</a></div><p>订单、客户留言、付款登记、退款申请和工单在对应管理栏目查看。页面可见且未编辑时，约 5 秒检查一次更新。</p></section>`;};
const contentLabels={heroTitle:'首页标题（第一行）',heroHighlight:'首页标题（强调行）',hero:'首页介绍',featuresLead:'功能区说明',shopLead:'价格区说明',goodsLead:'商品区说明',noticeTitle:'公告标题',noticeBody:'公告正文'};
function faqRow(item={},index=0){return `<section data-faq-row class="panel">${field('faq_question','问题','text',item.question||'')}${field('faq_answer','回答','textarea',item.answer||'')}<button type="button" class="portal-button" data-remove-faq>删除这条问答</button></section>`}
document.addEventListener('click',async e=>{
 const b=e.target.closest('[data-storefront-group],[data-storefront-content],[data-storefront-faq],[data-add-faq],[data-remove-faq]');if(!b)return;
 if(b.hasAttribute('data-remove-faq')){b.closest('[data-faq-row]').remove();return}
 if(b.hasAttribute('data-add-faq')){M.querySelector('[data-faq-list]').insertAdjacentHTML('beforeend',faqRow());return}
 b.disabled=true;
 try{
  storefrontAdmin=await api('/api/admin/storefront');
  if(b.dataset.storefrontGroup){
   const g=storefrontAdmin.catalog.items.find(g=>g.id===b.dataset.storefrontGroup);storefrontEdit={kind:'catalog',id:g.id,revision:storefrontAdmin.catalog.revision,group:g};
   const rows=g.variants.map((v,i)=>`<fieldset><legend>${esc(v.id)}</legend>${field('label_'+i,'套餐名称','text',v.label)}${field('price_'+i,'售价（元，留空表示待确认）','text',v.price_cents==null?'':(v.price_cents/100).toFixed(2),false)}<label><input type="checkbox" name="available_${i}" ${v.available?'checked':''}> 允许提交此套餐订单</label></fieldset>`).join('');
   modal('编辑前台商品',form('access-storefront-catalog',field('name','前台商品名称','text',g.name)+field('description','商品介绍','textarea',g.description,false)+`<label><input type="checkbox" name="visible" ${g.visible&&g.product_active?'checked':''}> 在前台展示此商品</label>`+rows,'保存并同步前台'));
  }else{
   const doc=storefrontAdmin.content;storefrontEdit={kind:'content',revision:doc.revision,content:doc.value};
   if(b.hasAttribute('data-storefront-faq'))modal('编辑常见问题',form('access-storefront-faq',`<div data-faq-list>${doc.value.faqs.map(faqRow).join('')}</div><button class="portal-button" type="button" data-add-faq>添加问答</button>`,'保存并同步前台'));
   else modal('编辑首页与公告',form('access-storefront-content',Object.entries(contentLabels).map(([k,label])=>field(k,label,['heroTitle','heroHighlight','noticeTitle'].includes(k)?'text':'textarea',doc.value[k],['heroTitle','heroHighlight'].includes(k))).join('')+`<label><input name="noticeEnabled" type="checkbox" ${doc.value.noticeEnabled?'checked':''}> 发布公告（首页与公告页展示）</label>`,'保存并同步前台'));
  }
 }catch(error){notify(error.message)}finally{b.disabled=false}
});
function storefrontPrice(value){if(value.trim()==='')return null;if(!/^\d+(\.\d{1,2})?$/.test(value))throw Error('售价最多保留两位小数');const [a,b='']=value.split('.');const amount=Number(a)*100+Number(b.padEnd(2,'0'));if(!Number.isSafeInteger(amount)||amount<1||amount>100000000)throw Error('售价须在 0.01 至 1,000,000 元之间');return amount}
document.addEventListener('submit',async e=>{
 const f=e.target.closest('form[data-form^="access-storefront-"]');if(!f)return;e.preventDefault();const submit=f.querySelector('[type=submit]');if(submit.disabled)return;submit.disabled=true;const error=f.querySelector('.form-error');error.textContent='';
 try{
  const values=Object.fromEntries(new FormData(f)),ctx=storefrontEdit;
  if(f.dataset.form==='access-storefront-catalog')await api('/api/admin/storefront/catalog',{id:ctx.id,revision:ctx.revision,name:values.name,description:values.description,visible:values.visible==='on',variants:ctx.group.variants.map((v,i)=>({id:v.id,label:values['label_'+i],price_cents:storefrontPrice(values['price_'+i]),available:values['available_'+i]==='on'}))});
  else{
   const content={...ctx.content};
   if(f.dataset.form==='access-storefront-faq')content.faqs=[...f.querySelectorAll('[data-faq-row]')].map(row=>({question:row.querySelector('[name=faq_question]').value,answer:row.querySelector('[name=faq_answer]').value}));
   else{for(const key of Object.keys(contentLabels))content[key]=values[key];content.noticeEnabled=values.noticeEnabled==='on'}
   await api('/api/admin/storefront/content',{revision:ctx.revision,content});
  }
  M.close();await refresh();notify('已保存，前台会同步显示');
 }catch(err){error.textContent=err.message;error.tabIndex=-1;error.focus()}finally{submit.disabled=false}
});
