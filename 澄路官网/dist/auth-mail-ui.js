// Code and challenge stay in this form only; never use local/session storage.
P.addEventListener('input',event=>{
 if(event.target.name!=='email')return;
 const f=event.target.form;if(!f?.elements.challenge_id)return;
 f.elements.challenge_id.value='';f.elements.email_code.value='';delete f.dataset.codeRequestKey;delete f.dataset.codeEmail;
 const status=f.querySelector('[data-email-code-status]');if(status)status.textContent='邮箱已更改，请为此邮箱重新获取验证码。';
});
P.addEventListener('click',async event=>{
 const b=event.target.closest('[data-email-code]');if(!b||b.disabled)return;
 const f=b.form,email=f.elements.email,purpose=authMode==='register'?'register':'reset';
 if(!email.reportValidity())return;
 const address=email.value.trim().toLowerCase();
 if(f.dataset.codeEmail!==address){delete f.dataset.codeRequestKey;f.dataset.codeEmail=address;}
 f.dataset.codeRequestKey ||= crypto.randomUUID();
 b.disabled=true;b.textContent='正在发送…';
 const status=f.querySelector('[data-email-code-status]');status.textContent='正在联系发信服务…';
 try{
  const result=await api('/api/auth/code',{email:address,purpose,request_key:f.dataset.codeRequestKey});
  if(!f.isConnected||email.value.trim().toLowerCase()!==address)return;
  f.elements.challenge_id.value=result.challenge_id;f.elements.email_code.value='';f.elements.email_code.focus();status.textContent=result.message;delete f.dataset.codeRequestKey;
  const until=Date.now()+result.retry_after*1000;
  const tick=()=>{if(!b.isConnected)return;const seconds=Math.max(0,Math.ceil((until-Date.now())/1000));b.textContent=seconds?`${seconds} 秒后重发`:'重新获取';b.disabled=seconds>0;if(seconds)setTimeout(tick,1000);};tick();
 }catch(error){
  if(f.isConnected){status.textContent=error.message;b.disabled=false;b.textContent='重新获取';if(error.status)delete f.dataset.codeRequestKey;}
 }finally{
  if(f.isConnected&&email.value.trim().toLowerCase()!==address){b.disabled=false;b.textContent='获取验证码';}
 }
});
