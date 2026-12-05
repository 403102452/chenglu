/* Versioned coverage operations. No financial default or automatic activation. */
(()=>{
 if(!adminMode)return;
 const originalSettings=settings;
 settings=()=>originalSettings()+`<section class="panel"><h2>Claude 保障条款</h2><p>查看生效条款和版本历史，明确确认后发布或停用。已登记的短窗口与历史退款证据保留。</p>${button('管理保障条款','data-coverage-admin="open"')}</section>`;
 const basisName={membership:'Claude 会员分项',order:'整笔套餐订单'};
 let snapshot=null,draft=null,generation=0;
 M.addEventListener('close',()=>{generation++;snapshot=null;draft=null});
 function terms(p){return `<p>退款基数：${esc(basisName[p.basis]||'未配置')}</p><p>每 ${esc(p.sampleSeconds)} 秒采样，每次最多登记 ${esc(p.leaseSeconds)} 秒。</p><p class="coverage-terms">${esc(p.terms)}</p>`}
 function errorAt(f,error){const node=f.querySelector('.form-error');node.textContent=error.message;node.tabIndex=-1;node.focus()}
 function showStatus(message=''){
  const {configuration:c,history,configuredBasis,activeRegistrations}=snapshot;
  modal('Claude 保障条款',`<div class="coverage-admin"><p role="status">${esc(message||'已读取当前配置')}</p><h3>${c.enabled?'已启用':'未启用'} · 版本 ${esc(c.revision)}</h3>
  <p>当前仍在已登记窗口内的记录：${esc(activeRegistrations)}。这不是设备实时在线数。</p>
  ${c.enabled?terms(c.policy):'<p>未向新登记提供生效条款，不会自动接受条款或承诺赔付。</p>'}
  <p>当前财务核算基数：${esc(basisName[configuredBasis]||'未配置，不能启用保障')}。此页面不能更改财务基数。</p>
  <p>证据为设备上报、官网留存，不构成远程防篡改证明；检测通过不保证不封号，退款仍须人工核验。</p>
  <div class="form-actions">${button(c.enabled?'发布新版本':'配置并启用',`data-coverage-admin="edit" ${configuredBasis?'':'disabled'}`,'primary')}${c.enabled?button('停用登记','data-coverage-admin="disable"'):''}${button('重新读取','data-coverage-admin="open"')}</div>
  <h3 class="coverage-history-title">版本历史（最近最多 ${esc(snapshot.historyLimit)} 个）</h3>${history.length?history.map(r=>`<details><summary>版本 ${esc(r.revision)} · ${r.enabled?'启用 / 更新':'停用'} · ${date(r.createdAt/1000)}</summary>${r.policy?terms(r.policy):'<p>停止后续登记与续报，已授予窗口及历史证据保留。</p>'}</details>`).join(''):'<p>尚未发布过条款。</p>'}</div>`)
 }
 async function load(message=''){
  const operation=++generation;
  modal('Claude 保障条款','<p role="status">正在读取当前条款…</p>');
  try{const value=await api('/api/admin/claude-coverage');if(operation!==generation||!M.open)return;snapshot=value;draft=null;showStatus(message)}
  catch(error){if(operation!==generation||!M.open)return;snapshot=null;draft=null;modal('Claude 保障条款',`<p role="alert">${esc(message?message+'，但重新读取失败：':'')}${esc(error.message)}</p>${button('重新读取','data-coverage-admin="open"')}`)}
 }
 function edit(){
  if(!snapshot?.configuredBasis)return;
  const p=draft||snapshot.configuration.policy||{};
  modal('发布保障条款',form('access-coverage-edit',`<p>将以当前版本 ${esc(snapshot.configuration.revision)} 为依据创建新版本。请自行填写已确认的条款与采样间隔，本页不预设商业规则。</p>
  <p>退款基数：${esc(basisName[snapshot.configuredBasis])}；按事发时剩余有效期核算，人工审核。</p>
  <label class="field">采样间隔（秒）<input name="sampleSeconds" type="number" min="5" max="300" step="1" value="${esc(p.sampleSeconds??'')}" required><small>5–300 秒</small></label>
  <label class="field">每次登记窗口（秒）<input name="leaseSeconds" type="number" min="6" max="900" step="1" value="${esc(p.leaseSeconds??'')}" required><small>大于采样间隔，最多 900 秒</small></label>
  <label class="field">展示给客户的完整条款<textarea name="terms" required maxlength="4000">${esc(p.terms||'')}</textarea><small>说明适用范围、停止条件及审核要求；不要填写任何账号或访问凭据。</small></label>`,'查看发布确认'))
 }
 function review(){
  modal(draft.enabled?'确认发布保障条款':'确认停用保障登记',form('access-coverage-confirm',
   (draft.enabled?terms(draft):'<p>停用后不再接受新的保障登记，现有登记在下一次续报时停止延续。</p>')+
   '<p>发布新版本或停用会终止旧版本的后续续报。已授予的短窗口、事发时条款和退款证据保留；离线时段不会补记。客户端需重新读取并明确接受新版本，不会静默迁移。</p>'+
   '<label><input name="confirmed" type="checkbox" required> 我已核对适用条款、财务基数及对现有登记的影响，确认提交本次变更</label>',draft.enabled?'确认发布新版本':'确认停用')+
   button(draft.enabled?'返回修改':'返回当前配置','data-coverage-admin="back"'))
 }
 document.addEventListener('click',async e=>{
  const b=e.target.closest('[data-coverage-admin]');if(!b||b.disabled)return;
  const action=b.dataset.coverageAdmin;
  if(action==='open'){await load();return}
  if(!snapshot)return;
  if(action==='edit'){draft=null;edit()}
  if(action==='disable'){draft={revision:snapshot.configuration.revision,enabled:false};review()}
  if(action==='back'){if(draft?.enabled)edit();else showStatus()}
 });
 document.addEventListener('submit',async e=>{
  const f=e.target.closest('form[data-form^="access-coverage-"]');if(!f)return;e.preventDefault();
  const b=f.querySelector('[type=submit]');if(b.disabled||!snapshot)return;b.disabled=true;f.querySelector('.form-error').textContent='';
  const operation=generation;
  try{
   const values=Object.fromEntries(new FormData(f));
   if(f.dataset.form==='access-coverage-edit'){
    const sample=Number(values.sampleSeconds),lease=Number(values.leaseSeconds);
    if(!Number.isInteger(sample)||sample<5||sample>300||!Number.isInteger(lease)||lease<=sample||lease>900)throw Error('登记窗口必须大于采样间隔；间隔为 5–300 秒，窗口最多 900 秒。');
    if(!values.terms.trim())throw Error('请填写完整条款。');
    draft={revision:snapshot.configuration.revision,enabled:true,sampleSeconds:sample,leaseSeconds:lease,terms:values.terms.trim(),basis:snapshot.configuredBasis};review();return;
   }
   if(!draft||values.confirmed!=='on')throw Error('请明确确认本次条款变更。');
   await api('/api/admin/claude-coverage/policy',{...draft,confirmed:true});
   if(operation!==generation||!M.open)return;
   await load('变更已保存');
  }catch(error){if(operation===generation&&f.isConnected)errorAt(f,error)}finally{if(b.isConnected)b.disabled=false}
 });
})();
