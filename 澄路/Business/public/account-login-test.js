const params=new URLSearchParams(location.hash.slice(1)),credential={id:params.get('id'),nonce:params.get('nonce')};
history.replaceState(null,'',location.pathname);
const state=document.querySelector('#state'),choices=document.querySelector('#choices');
const labels={pending:'等待你选择本机模拟结果',completed:'本机测试流程完成',failed:'本机测试流程失败',cancelled:'已取消',expired:'链接已过期，请重新创建任务',revoked:'权益失效，任务已撤销'};
let ended=false,busy=false;
async function call(path,extra={}){const response=await fetch('/api/account-login/'+path,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({...credential,...extra})});const result=await response.json();if(!response.ok)throw new Error(result.error||'测试请求未完成');return result.data}
function show(data){ended=data.state!=='pending';state.textContent=`${data.label} · ${data.kind==='invite'?'邀请':'登录'}测试：${labels[data.state]||data.state}。${data.detail||'仅本机模拟，不代表第三方认证。'}`;choices.hidden=ended}
async function refresh(){if(ended||busy)return;try{show(await call('context'))}catch(error){state.textContent=error.message;choices.hidden=true;ended=true}}
for(const outcome of ['success','failure'])document.querySelector('#'+outcome).addEventListener('click',async()=>{if(busy)return;busy=true;choices.querySelectorAll('button').forEach(b=>b.disabled=true);try{show(await call('complete',{outcome,confirmTest:true}))}catch(error){state.textContent=error.message;choices.hidden=true;ended=true}finally{busy=false}});
refresh();const timer=setInterval(()=>{if(ended){clearInterval(timer);return}refresh()},2000);
