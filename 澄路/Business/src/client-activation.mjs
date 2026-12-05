import {randomUUID} from 'node:crypto';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';

// A merchant-issued code is the credential. No user login or separate device
// form is needed; the existing one-installation entitlement remains enforced.
export class ClientActivation {
  constructor(business){this.b=business;this.s=business.s;this.attempts=[]}
  activate(input){
    const now=this.b.now();this.attempts=this.attempts.filter(t=>now-t<60000);
    if(this.attempts.length>=20)throw new Fault(429,'激活尝试过于频繁，请一分钟后重试');
    this.attempts.push(now);
    const {code,installation,requestKey}=input;
    if(typeof code!=='string'||!/^TEST-[A-F0-9]{40}$/.test(code)||!/^mac-[a-f0-9]{64}$/.test(installation||'')||!/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(requestKey||''))throw new Fault(400,'激活码或安装请求格式不正确');
    return this.s.transaction(()=>{
      const license=this.s.get('SELECT * FROM licenses WHERE code_hash=?',hash(code));
      const user=license&&this.s.get('SELECT * FROM users WHERE id=? AND disabled=0',license.user_id);
      if(!user||!this.b.licenseActive(license))throw new Fault(403,'激活码无效、尚未生效或已到期，请联系发码方');
      const key='client-activation:'+requestKey,prior=this.s.recordByID('client-activation',key);
      let result;
      if(prior){
        if(prior.owner!==user.id||prior.data.codeHash!==hash(code)||prior.data.installation!==installation)throw new Fault(409,'激活重试与原请求不一致');
        if(prior.data.expiresAt<=now)throw new Fault(409,'激活重试已过期，请重新提交');
        result=this.s.decrypt(prior.data.secret);this.b.deviceAuth(result.deviceToken);
      }else{
        result=this.b.activate(user,{code,installation,name:'澄路客户端',platform:'macos'},{codeOnly:true});
        this.s.record('client-activation',key,user.id,{codeHash:hash(code),installation,expiresAt:now+300000,secret:this.s.encrypt(result)});
        this.s.audit(user.id,'client.activate-code',license.id);
      }
      const receipt=this.s.signed({schema:1,mode:this.b.mode,topic:'client-code-activation',deviceId:result.deviceId,tokenHash:hash(result.deviceToken),codeHash:hash(code),installation,requestKey,licenseId:license.id,issuedAt:now,expiresAt:now+60000});
      return {deviceId:result.deviceId,deviceToken:result.deviceToken,receipt};
    });
  }
  issue(admin,input){
    this.b.admin(admin);
    if(input.confirmTest!==true)throw new Fault(400,'本机发放仅用于验收，不产生真实付款');
    const user=this.s.get('SELECT * FROM users WHERE id=? AND disabled=0',input.userId),plan=this.s.get('SELECT * FROM plans WHERE id=? AND active=1',input.planId);
    if(!user||!plan)throw new Fault(400,'账号或套餐不存在');
    if(typeof input.requestKey!=='string'||input.requestKey.length<16||input.requestKey.length>100)throw new Fault(400,'发放请求编号无效');
    return this.s.transaction(()=>{
      const key='client-issue:'+input.requestKey,prior=this.s.recordByID('client-issue',key);
      if(prior){if(prior.owner!==user.id||prior.data.planId!==plan.id)throw new Fault(409,'发放请求编号冲突');return {...prior.data,code:this.b.revealCode(user,prior.data.licenseId).code,testOnly:true}}
      const orderId=randomUUID();
      this.s.run("INSERT INTO orders(id,user_id,kind,plan_id,amount,state,request_key,created,paid) VALUES(?,?,?,?,?,'paid',?,?,?)",orderId,user.id,'purchase',plan.id,plan.price,'admin-acceptance:'+input.requestKey,this.b.now(),this.b.now());
      this.s.record('order-terms',orderId+':terms',user.id,this.b.planTerms(plan));
      const licenseId=this.b.issueLicense(user.id,this.b.planTerms(plan),orderId,false,{startNow:true,deferAccount:true});
      const result={orderId,licenseId,planId:plan.id};this.s.record('client-issue',key,user.id,result);
      this.s.audit(admin.id,'client.acceptance-issue',licenseId,{orderId,testOnly:true,reason:'merchant-authorized local client acceptance; no payment received'});
      return {...result,code:this.b.revealCode(user,licenseId).code,testOnly:true};
    });
  }
}
