'use strict';
let attempt=null;
const form=document.querySelector('#activation'),result=document.querySelector('#result');
fetch('/api/public').then(r=>r.json()).then(r=>{document.querySelector('#authority').textContent=(r.data.localTest?'隔离联调环境 · ':'官网授权服务 · ')+r.data.website}).catch(()=>{document.querySelector('#authority').textContent='服务信息读取失败，请重启客户端后重试'});
form.addEventListener('submit',async event=>{
 event.preventDefault();const button=form.querySelector('button');if(button.disabled)return;
 button.disabled=true;result.textContent='正在核对授权并保存设备凭据…';
 try{
  if(!window.webkit?.messageHandlers?.chengluBusiness)throw Error('请在澄路客户端中绑定设备');
  const installation=await prepareDeviceBinding(),code=form.elements.code.value.trim();
  if(!attempt||attempt.code!==code)attempt={code,requestKey:crypto.randomUUID()};
  // Native code selects the protected management transport, verifies the signed
  // activation receipt and writes Keychain. No device token enters this page.
  await requestNativeDevice('websiteActivate',attempt);
  form.reset();attempt=null;result.textContent='设备凭据已保存。请同步出口并完成节点检测；这不代表网络已经连通。';
 }catch(error){result.textContent=error.message;result.focus()}finally{button.disabled=false}
});
