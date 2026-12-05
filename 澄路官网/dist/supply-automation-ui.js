/* Queue control stays in Account Supply; execution happens in the owned worker. */
let supplyAutomation={tasks:[],workers:[],server_time:0,schedules:[]};
const refreshBeforeSupplyAutomation=refresh;
refresh=async function(...args){if(user&&adminMode&&user.role==='admin')supplyAutomation=await api('/api/admin/supply');return await refreshBeforeSupplyAutomation(...args);};
const supplyBeforeAutomation=supplyView;
const supplyTaskLabels={waiting_mailbox:'等待邮箱准备',queued:'等待执行器',running:'正在执行',succeeded:'已完成',needs_action:'需要处理',failed:'执行失败',cancelled:'已取消'};
const healthLabels={alive:'本次登录态可用',login_required:'需要重新登录',restricted:'页面报告受限',unknown:'未能确认',unsupported:'检测暂未适配'};
function automationPanel(){
 const online=supplyAutomation.workers.some(w=>supplyAutomation.server_time-w.last_seen<90);
 return `<section class="panel"><div class="panel-heading"><h2>自动注册与存活检查</h2><span role="status">${online?'执行器最近在线':'执行器未连接或已离线'}</span></div><p class="panel-subtitle">选择批次提交任务，执行器按顺序处理并自动写回。邮箱未就绪时等待；验证、协议和付费步骤会显示具体待办。检查只核对登录态，不代表会员权益。</p>${(opsData.batches||[]).map(b=>`<p class="password-tip">${esc(b.id)} · ${esc(b.product_id)} ${button('批量自动注册',`data-supply-enqueue="register" data-batch="${esc(b.id)}"`,'primary')} ${button('批量存活检查',`data-supply-enqueue="health" data-batch="${esc(b.id)}"`)} ${button('定时检查：'+((supplyAutomation.schedules||[]).find(s=>s.batch_id===b.id)?.hours?String(supplyAutomation.schedules.find(s=>s.batch_id===b.id).hours)+' 小时':'关闭'),`data-supply-schedule="${esc(b.id)}"`)}</p>`).join('')}<details><summary>执行器连接方法</summary><p>下载交付包中的“澄路注册助手”，配置官网地址、管理员密码文件和自有邮箱，然后运行：</p><code>python supply_worker.py --config registration-config.json --apply --watch --limit 10</code><p>执行器运行在你的专用电脑上。结果自动入库，无需导出或手动导入。未连接时任务保留在队列中。</p></details><div class="table-wrap"><table class="portal-table registration-table supply-task-table"><thead><tr><th>账号</th><th>任务 / 进度</th><th>结果与处理原因</th><th>最近存活检查</th><th>操作</th></tr></thead><tbody>${supplyAutomation.tasks.map(t=>{const a=opsData.accounts.find(a=>a.id===t.account_id),health=a?.health;return `<tr><td data-label="账号">${esc(t.email)}</td><td data-label="任务 / 进度">${t.kind==='register'?'平台注册':'存活检查'}<small>${esc(supplyTaskLabels[t.status]||t.status)}</small></td><td data-label="结果与处理原因">${esc(t.note||'等待处理')}<small>${date(t.updated_at)}</small></td><td data-label="最近存活检查">${health?`${esc(healthLabels[health.outcome]||health.outcome)}<small>${date(health.checked_at)} · ${esc(health.note)}</small>`:'尚未检查'}</td><td data-label="操作">${['queued','waiting_mailbox'].includes(t.status)?button('取消等待',`data-supply-cancel="${esc(t.id)}"`):t.status==='needs_action'&&t.lease_until&&t.lease_until<supplyAutomation.server_time&&t.note.startsWith('执行器失联')?button('核对中断',`data-supply-resolve="${esc(t.id)}"`):''}</td></tr>`;}).join('')||'<tr><td colspan="5">尚未提交自动任务</td></tr>'}</tbody></table></div></section>`;
}
supplyView=function(){return automationPanel()+supplyBeforeAutomation();};
document.addEventListener('click',async e=>{
 const b=e.target.closest('[data-supply-enqueue],[data-supply-cancel]');if(!b)return;b.disabled=true;
 try{if(b.dataset.supplyCancel){await api('/api/admin/supply/cancel',{id:b.dataset.supplyCancel});await refresh();notify('等待任务已取消');return;}
 const kind=b.dataset.supplyEnqueue,batch=b.dataset.batch;
 let mailbox=null;
 if(kind==='register'&&opsData.accounts.some(a=>a.batch_id===batch&&a.status==='mailbox_pending'))mailbox=await api('/api/admin/mailbox-jobs/preview',{batch_id:batch});
 modal(kind==='register'?'提交批量自动注册':'提交批量存活检查',form('access-supply-enqueue',`<p>批次：${esc(batch)}</p><p>${kind==='register'?'先准备邮箱，再自动领取注册任务；成功后写回 IP、核验时间和加密凭据，进入待充值会员。':'使用执行器已有的专用浏览器档案检查登录态；没有档案时记录未知，不会判定封号。'}</p>${mailbox?`<p>邮箱将${mailbox.provider==='cloudflare'?'转发到 '+esc(mailbox.forward_to):'向恢复邮箱 '+esc(mailbox.recovery_email)+' 发送设密邀请'}。</p><label class="switch-field"><input type="checkbox" name="confirm_mailbox" required>确认使用上述收件方式</label>`:''}`,'提交任务',`data-kind="${esc(kind)}" data-batch="${esc(batch)}" data-mailbox="${mailbox?'1':''}" data-scope="${esc(mailbox?.scope||'')}" data-provider="${esc(mailbox?.provider||'')}"`));
 }catch(error){notify(error.message);}finally{if(b.isConnected)b.disabled=false;}
});
document.addEventListener('submit',async e=>{
 const f=e.target.closest('form[data-form="access-supply-enqueue"]');if(!f)return;e.preventDefault();if(f.dataset.busy)return;f.dataset.busy='1';const b=f.querySelector('[type=submit]');b.disabled=true;
 try{f.dataset.requestKey ||= crypto.randomUUID();await api('/api/admin/supply/enqueue',{kind:f.dataset.kind,batch_id:f.dataset.batch,request_key:f.dataset.requestKey,prepare_mailbox:f.dataset.mailbox==='1',scope:f.dataset.scope,confirm_routing:f.elements.confirm_mailbox?.checked&&f.dataset.provider==='cloudflare',send_invitations:f.elements.confirm_mailbox?.checked&&f.dataset.provider!=='cloudflare'});M.close();await refresh();notify('任务已入队，执行结果会自动显示');}
 catch(error){f.querySelector('.form-error').textContent=error.message;}finally{delete f.dataset.busy;if(b.isConnected)b.disabled=false;}
});

document.addEventListener('click',e=>{
 const b=e.target.closest('[data-supply-schedule],[data-supply-resolve]');if(!b)return;
 if(b.dataset.supplySchedule){const batch=b.dataset.supplySchedule,hours=(supplyAutomation.schedules||[]).find(s=>s.batch_id===batch)?.hours||0;modal('定时存活检查',form('access-supply-schedule','<p>执行器在线时按间隔检查；离线期间不生成虚假的检测结果。默认关闭。</p>'+selectField('hours','检查间隔',[['0','关闭'],['6','每 6 小时'],['24','每天']],String(hours)),'保存',`data-batch="${esc(batch)}"`));}
 else modal('核对执行中断',form('access-supply-resolve','<p>优先重启原执行器，让它回传保存的结果。仅在无法恢复时，先停止旧执行器并检查官方账号及本地报告，再解除占用。不要对已注册账号重复注册。</p>'+field('note','核对结果','textarea')+'<label class="switch-field"><input name="confirmed" type="checkbox" required>已停止原执行器并核对结果</label>','记录核对结果',`data-id="${esc(b.dataset.supplyResolve)}"`));
});
document.addEventListener('submit',async e=>{
 const f=e.target.closest('form[data-form="access-supply-schedule"],form[data-form="access-supply-resolve"]');if(!f)return;e.preventDefault();if(f.dataset.busy)return;f.dataset.busy='1';const b=f.querySelector('[type=submit]');b.disabled=true;
 try{if(f.dataset.form==='access-supply-schedule')await api('/api/admin/supply/schedule',{batch_id:f.dataset.batch,hours:Number(f.elements.hours.value)});else await api('/api/admin/supply/resolve',{id:f.dataset.id,note:f.elements.note.value,confirmed:f.elements.confirmed.checked});M.close();await refresh();notify('已保存');}catch(error){f.querySelector('.form-error').textContent=error.message;}finally{delete f.dataset.busy;if(b.isConnected)b.disabled=false;}
});
