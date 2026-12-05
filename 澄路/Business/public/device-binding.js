'use strict';
// A native postMessage is only delivery, not proof that Keychain accepted it.
async function requestNativeDevice(type,data){
  const native=window.webkit?.messageHandlers?.chengluBusiness;
  if(native){
    const requestId=crypto.randomUUID();
    return await new Promise((resolve,reject)=>{
      const cleanup=()=>{clearTimeout(timer);window.removeEventListener('chenglu-device-saved',receive)};
      const receive=event=>{if(event.detail?.requestId!==requestId)return;cleanup();event.detail.ok?resolve(event.detail.installation):reject(new Error(event.detail.error||'设备凭据未保存，请重试'))};
      const timer=setTimeout(()=>{cleanup();reject(new Error('没有收到客户端保存确认。请保持此窗口，重试同一操作；设备已恢复时不会重复轮换。'))},type==='websiteActivate'?240000:30000);
      window.addEventListener('chenglu-device-saved',receive);
      try{native.postMessage({type,requestId,data})}catch(error){cleanup();reject(error)}
    });
  }
}
async function prepareDeviceBinding(){const id=await requestNativeDevice('deviceBindingReady',{});if(window.webkit?.messageHandlers?.chengluBusiness&&!/^mac-[a-f0-9]{64}$/.test(id||''))throw new Error('无法确认本机硬件标识，请联系客服');return id}
async function saveDeviceActivation(value,installation){
  await requestNativeDevice('deviceActivated',value);
  const native=window.webkit?.messageHandlers?.chengluBusiness;
  localStorage.setItem('chenglu-test-install',installation);
  // Native tokens live in Keychain; only the standalone test browser keeps a
  // session-scoped credential for inspecting its local business flow.
  if(!native)sessionStorage.setItem('chenglu-device',JSON.stringify(value));
  else sessionStorage.removeItem('chenglu-device');
}
