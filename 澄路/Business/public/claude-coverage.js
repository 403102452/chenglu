'use strict';
let claudeRecords=null;
async function claudeView(container,admin=false){
 const data=await api(admin?'/admin/claude':'/claude/coverage');claudeRecords=data;
 container.innerHTML+=`<section class="panel"><h3>Claude 节点筛选与封号保障</h3><p>自带机场通过检测后也可登记。退款按封号发生时的剩余有效期比例计算，精确到毫秒，金额向下取整到分；审核等待不减少金额。</p><p class="muted">本机测试保障，仅退本系统对应订单。IP 信誉不是封号概率，检测通过不代表不会封号，也不验证实际所在地、账号使用行为或平台资格。</p><p class="muted">先绑定设备 → 客户端逐节点检测 → 选择通过的出口并开启系统防护 → 登记保障。后台每20秒核验防护；每次授予60秒时段，短暂失联有该时段内宽限。出口变化、会话变化、信誉到期或后台停止后不再续期，已授予时段保留。请在封号后30天内申请。</p></section>`;
 if(admin){const settings=await api('/admin/reputation');container.innerHTML+=`<section class="panel"><h3>线路检测 · ${esc(settings.provider)}</h3><p>${settings.configured?'检测数据可用':'数据待更新，暂待复检'} · ${esc(settings.policy.version)}</p><p class="muted">默认免费：网络归属 + 公开风险名单。命中至少 3 个来源则排除，1–2 个来源待复检；数据缺失或过期不放行。不含商业风险评分，不保证 Claude 可用。</p>${settings.free?.updatedAt?`<p>免费数据更新：${esc(new Date(settings.free.updatedAt*1000).toLocaleString())} · 有效至 ${esc(new Date(settings.free.expiresAt*1000).toLocaleString())}</p>`:''}${settings.free?.lastError?`<p>${esc(settings.free.lastError)}</p>`:''}<details><summary>可选商业检测</summary>${button('配置 IPQS Key','claude-key')}${settings.ipqsConfigured?button('移除 Key，恢复免费检测','claude-remove-key'):''}</details></section>`}
 container.innerHTML+=`<h3>信誉检测记录</h3>${table(['出口 / 设备','结果','有效期','操作'],data.screens.map(s=>[esc(s.ip)+'<br><small>'+esc(s.deviceId)+'</small>',tag(s.verdict==='passed'?'信誉通过':s.verdict==='excluded'?'已隔离':'待复检')+'<br>'+esc(s.reason)+(s.evidenceMode==='fixture'?'<br>模拟信誉数据':''),date(s.expiresAt),!admin&&s.verdict==='passed'&&s.expiresAt>Date.now()&&me.devices.some(d=>d.id===s.deviceId&&!d.revoked)&&me.licenses.some(l=>l.id===s.licenseId&&l.effective)?button('登记此出口的测试保障','claude-enroll',s.id):'']))}`;
 container.innerHTML+=`<h3>已授予的保障时段</h3>${table(['账号 / 出口','保障时段','当前状态','操作'],data.coverages.map(c=>[esc(c.label)+'<br>'+esc(c.ip),date(c.startsAt)+'<br>至 '+date(c.coveredUntil),tag(c.current?'正在续期':'待复检 / 历史时段')+(c.evidenceMode==='fixture'?'<br>模拟测试保障':''),!admin?(data.claims.some(r=>r.orderId===c.orderId)?'查看下方申请记录':button('申请封号退款','claude-claim',c.id)):esc(c.owner)]))}`;
 container.innerHTML+=`<h3>封号退款与申诉</h3>${table(['账号 / 封号时间','固定退款试算','状态 / 审核说明','操作'],data.claims.map(c=>[esc(c.label)+'<br>'+date(c.occurredAt),money(c.amount)+'<br>折抵退余额 '+money(c.creditToWallet),tag(c.state)+'<br>'+esc(c.reviewReason||'待核验封号证据'),button('证据与工单','ticket',c.ticketId)+(admin&&c.state==='pending'?button('审核','claude-review',c.id):admin&&c.state==='revoking'?button('查看撤权进度','refund-revocation',c.refundId):!admin&&c.state==='rejected'?button('补充说明并申诉','claude-appeal',c.id):'')]))}`;
}
async function claudeAction(name,id){
 if(!name.startsWith('claude-'))return false;
 if(name==='claude-key'){modal('配置 IPQS',[{name:'apiKey',label:'IPQS API Key',type:'password'}],d=>api('/admin/reputation',d),{note:'只在本机服务端加密保存，不回显、不发送订阅地址或节点密码。'});return true}
 if(name==='claude-remove-key'){modal('移除 IPQS Key',[{name:'confirmed',label:'确认移除，后续使用免费基础检测',type:'checkbox',required:true}],()=>api('/admin/reputation',{remove:true}));return true}
 if(name==='claude-enroll'){
  const accounts=(await api('/accounts')).filter(a=>a.state==='assigned'&&a.entitlementActive);if(!accounts.length)throw new Error('需先完成有限期套餐付款与账号交付');const requestKey=crypto.randomUUID();
  modal('登记 Claude 测试保障',[{name:'accountId',label:'对应交付账号',type:'select',options:accounts.map(a=>({value:a.id,label:a.label}))},{name:'accepted',label:'已阅读保障时段、剩余期限退款与30天申请规则',type:'checkbox',required:true},{name:'confirmTest',label:'确认本机测试保障，不产生真实赔付',type:'checkbox',required:true}],d=>api('/claude/coverage',{...d,screenId:id,requestKey,policyVersion:claudeRecords.policy.version}),{note:'需要当前系统防护出口与检测一致，并独立验证 Claude 入口。检查约10秒，请保持连接。',label:'核验并登记'});return true;
 }
 if(name==='claude-claim'){
  const c=claudeRecords.coverages.find(x=>x.id===id),requestKey=crypto.randomUUID();let attachmentIDs;
  modal('申请 Claude 封号退款',[{name:'occurredAt',label:'封号发生时间（当前设备本地时区）',type:'datetime-local',step:1},{name:'reason',label:'封号通知内容、发生经过及时间依据',type:'textarea'},{name:'evidence',label:'封号通知截图或文本（500KB以内，可选）',type:'file',required:false},{name:'confirmTest',label:'确认申请本机测试退款',type:'checkbox',required:true}],async d=>{if(!attachmentIDs)attachmentIDs=await upload(d.evidence);return api('/claude/claims',{coverageId:id,occurredAt:new Date(d.occurredAt).getTime(),reason:d.reason,attachments:attachmentIDs,confirmTest:d.confirmTest,requestKey})},{note:`保障时段：${date(c.startsAt)} 至 ${date(c.coveredUntil)}。HTTP 403 或入口不通不能直接认定封号。申请提交后固定该时点退款试算，审核核验证据。`});return true;
 }
 if(name==='claude-review'){
  const c=claudeRecords.claims.find(x=>x.id===id);
  modal('审核 Claude 保障退款',[{name:'decision',label:'审核结论',type:'select',options:[{value:'approve',label:'通过并执行测试退款'},{value:'reject',label:'驳回，可补充证据申诉'}]},{name:'evidenceVerified',label:'已核验真实封号通知及时间，非仅 HTTP 403',type:'checkbox'},{name:'reason',label:'审核说明',type:'textarea'},{name:'confirmTest',label:'确认测试账本操作',type:'checkbox',required:true}],d=>api('/admin/claude/review',{id,...d}),{note:`按 ${date(c.occurredAt)} 固定试算：原测试渠道 ${money(c.amount)}，升级折抵退余额 ${money(c.creditToWallet)}。通过后撤销整个关联套餐；有线路撤权任务时等待回执后才记账，批准金额不随等待扣减。`});return true;
 }
 if(name==='claude-appeal'){modal('补充证据说明',[{name:'reason',label:'申诉说明（新附件可先通过关联工单上传）',type:'textarea'}],d=>api('/claude/claims/appeal',{id,...d}),{note:'原封号时间与退款试算保留，最多三次申诉；之后仍可通过工单沟通。'});return true}
 return true;
}
