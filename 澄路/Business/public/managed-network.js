'use strict';
function networkTermsHTML(policy={},executed=false) {
  policy=policy||{};
  const escape=value=>String(value??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const limit=(value,unit)=>value==null?'未约定':escape(value)+' '+unit;
  const permission=value=>({allowed:'包含',excluded:'不包含',unspecified:'未约定'}[value]||'未知');
  return `<p>自营网络条款：月额度 ${limit(policy.monthlyBytes==null?null:policy.monthlyBytes/1000000000,'GB')}；速率 ${limit(policy.rateMbps,'Mbps')}；连接数 ${limit(policy.connections,'个')}。</p><p>视频：${permission(policy.video)}；文件下载：${permission(policy.downloads)}；超限：${{suspend:'暂停自营线路',notify:'提醒',unspecified:'未约定'}[policy.overage]||'未知'}。</p><p>停用时已有连接：${{disconnect:'断开',grace:'宽限 '+limit(policy.graceSeconds,'秒'),unspecified:'未约定'}[policy.existingConnections]||'未知'}。${executed?'额度、速率和连接数由接入服务执行':'条款本身不代表限制已生效，请查看线路执行回执'}；未做内容识别。</p>`;
}
function managedNetworkHTML(network) {
  if(!network)return '<p>自营线路状态未接入：用量、限制执行与三段诊断均未知。</p>';
  const escape=value=>String(value??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const authority=network.authority||{},usage=network.usage||{},fresh=authority.enforced===true&&usage.state==='measured';
  const stopped=authority.credentialRevocation==='confirmed',draining=authority.existingConnections==='draining';
  const entitlement=network.entitlement==='active'?'分配有效':stopped?(draining?'已拒绝新连接；已有连接宽限中':'接入服务已确认停用，连接已断开'):'本机分配已撤销；上游停用待执行';
  const details=fresh?`接入服务已回执（本机验证）：上传 ${escape(usage.uploadBytes)} 字节，下载 ${escape(usage.downloadBytes)} 字节，当前 ${escape(usage.connections)} 个连接。<br>计量月份 ${escape(usage.period)}（UTC）；采样 ${escape(new Date(usage.measuredAt).toLocaleString('zh-CN'))}。只计 TCP 转发载荷，含上下行；不含 UDP。`:'远端鉴权与限制：未接入或回执已过期；已用流量、当前连接数：未知。';
  const observation=stage=>{const d=network.diagnostics?.find(d=>d.stage===stage);return fresh&&Number.isSafeInteger(d?.measuredAt)&&d.measuredAt<=Date.now()&&Date.now()-d.measuredAt<90000?d:null};
  const entry=observation('client-entry'),exit=observation('entry-exit'),target=observation('exit-target');
  const targetText=target?({'http-response':'Claude 返回 HTTP '+escape(target.httpStatus)+'，不代表账号登录可用','http-denied':'Claude 返回 HTTP '+escape(target.httpStatus)+'，目标拒绝或限流，不等于全网断线','http-error':'Claude 返回 HTTP '+escape(target.httpStatus)+'，目标返回非预期响应','dns-failed':'执行器解析 Claude IPv4 失败','connect-failed':'执行器到 Claude 的 TCP 连接失败','tls-failed':'执行器到 Claude 的 TLS 校验或握手失败','http-failed':'TLS 已连接，HTTP 响应未完成',timeout:'探测超时，具体环节未确定','upstream-unavailable':'上游出口不可用，尚未完成 Claude 探测'}[target.state]||'Claude 状态未知'):'Claude 状态未知';
  const diagnostic=`客户端到入口：${entry?.state==='observed'?'近期收到本用户连接，不代表当前设备在线':'未知，尚无近期样本'}；入口到出口：${({'same-host':'同机执行器，公网 IP 仍需核验','upstream-connected':'已建立固定上游 TLS 隧道，公网 IP 仍需核验','upstream-connect-failed':'固定上游连接失败，未回退直连','upstream-tls-failed':'固定上游 TLS 失败，未回退直连','upstream-denied':'固定上游拒绝或未完成握手，未回退直连','upstream-timeout':'固定上游握手超时，未回退直连'}[exit?.state]||'未知')}；出口到目标：${targetText}。独立 HTTPS 探测不读取对话或账号，结果 90 秒后失效。`;
  const times=[entry,exit,target].filter(Boolean).map(d=>d.measuredAt+90000);
  const until=fresh&&Number.isSafeInteger(usage.measuredAt)?Math.min(usage.measuredAt+15000,...times):Date.now();
  return `<section class="panel"><h3>自营线路权益</h3><p>${entitlement}</p>${networkTermsHTML(network.policy,fresh)}<p>${details}</p><p data-network-diagnostics-until="${until}">${diagnostic}</p><p>多个用户可共享固定出口 IP，各自凭据分别管理。公网出口仍需实测。仅在当前出口内选线，自营线路不混入自带订阅的自动切换组。</p></section>`;
}
function expireManagedNetworkDiagnostics(root,now=Date.now()) {
  for(const element of root.querySelectorAll('[data-network-diagnostics-until]')){
    const until=Number(element.getAttribute('data-network-diagnostics-until'));
    if(!Number.isFinite(until)||until<=now){element.textContent='分段诊断已过期，当前入口、出口与 Claude 状态未知。请刷新页面获取新的执行器回执。';element.removeAttribute('data-network-diagnostics-until')}
  }
}
if(typeof document!=='undefined'){
  setInterval(()=>expireManagedNetworkDiagnostics(document),1000);
  document.addEventListener('visibilitychange',()=>expireManagedNetworkDiagnostics(document));
}
