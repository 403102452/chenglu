import {randomBytes} from 'node:crypto';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';
const check=(ok,message,status=400)=>{if(!ok)throw new Fault(status,message)};
const identifier=value=>{check(typeof value==='string'&&/^[A-Za-z0-9:-]{8,100}$/.test(value),'任务或账号编号无效');return value};

// This provider intentionally exercises only the local task lifecycle. A
// browser callback here cannot assert any third-party authentication success.
export class AccountLogin {
 constructor(business){this.b=business;this.s=business.s}
 now(){return this.b.now()}
 entitled(owner,accountId,licenseId){
  const user=this.s.get('SELECT disabled FROM users WHERE id=?',owner),account=this.s.get('SELECT * FROM inventory WHERE id=?',accountId);
  if(!user||user.disabled||!account||account.user_id!==owner||account.state!=='assigned'||(licenseId&&account.license_id!==licenseId))return null;
  const license=this.s.get('SELECT * FROM licenses WHERE id=?',account.license_id);
  return this.b.licenseActive(license)?account:null;
 }
 refresh(row){
  if(row.data.state==='pending'){
   const state=row.data.expiresAt<=this.now()?'expired':!this.entitled(row.owner,row.data.accountId,row.data.licenseId)?'revoked':null;
   if(state){row={...row,data:{...row.data,state,endedAt:this.now()}};this.s.transaction(()=>{this.s.record('account-login',row.id,row.owner,row.data);this.s.audit(row.owner,'account.login.'+state,row.id,{accountId:row.data.accountId})})}
  }
  return row;
 }
 safe(row){const {nonceHash,secret,...data}=row.data;return {id:row.id,...data,testOnly:true,externalLoginConfigured:false,scope:'local-sandbox'}}
 owned(u,id){const row=this.b.owner(u,this.s.recordByID('account-login',identifier(id)));return this.refresh(row)}
 list(u){this.b.reconcileRenewals(u.id);return this.s.records('account-login',u.id).map(r=>this.refresh(r)).sort((a,b)=>b.data.createdAt-a.data.createdAt).slice(0,50).map(r=>this.safe(r))}
 start(u,input){
  this.b.requireAgreement(u);check(input.confirmTest===true,'请确认仅验证本机测试登录或邀请流程');
  const accountId=identifier(input.accountId),requestKey=identifier(input.requestKey),kind=input.kind;
  check(['login','invite'].includes(kind),'只支持本机登录或邀请测试');
  this.b.reconcileRenewals(u.id);const account=this.entitled(u.id,accountId);check(account,'账号未交付、已到期、已替换或无权使用',403);
  const tid='account-login-'+hash(u.id+':'+requestKey),prior=this.s.recordByID('account-login',tid);
  if(prior){check(prior.owner===u.id&&prior.data.accountId===accountId&&prior.data.kind===kind,'请求编号已用于其他内容',409);return this.safe(this.refresh(prior))}
  const history=this.s.records('account-login',u.id).map(r=>this.refresh(r));
  check(!history.some(r=>r.data.accountId===accountId&&r.data.state==='pending'),'此账号已有进行中的测试，请查看或取消后再创建',409);
  check(history.filter(r=>r.data.createdAt>this.now()-3600000).length<10,'测试任务过于频繁，请稍后重试',429);
  const nonce=randomBytes(32).toString('base64url'),now=this.now(),data={accountId,licenseId:account.license_id,label:account.label,kind,state:'pending',createdAt:now,expiresAt:now+5*60000,nonceHash:hash(nonce),secret:this.s.encrypt({nonce})};
  this.s.transaction(()=>{this.s.record('account-login',tid,u.id,data);this.s.audit(u.id,'account.login.start',tid,{accountId,kind,testOnly:true})});
  return this.safe({id:tid,owner:u.id,data});
 }
 status(u,input){return this.safe(this.owned(u,input.id))}
 open(u,input){
  const row=this.owned(u,input.id);check(row.data.state==='pending','测试任务已结束或权益已失效',409);
  const {nonce}=this.s.decrypt(row.data.secret);this.s.audit(u.id,'account.login.open',row.id,{kind:row.data.kind});
  return {id:row.id,url:'/account-login-test#'+new URLSearchParams({id:row.id,nonce}),expiresAt:row.data.expiresAt,testOnly:true};
 }
 cancel(u,input){
  const row=this.owned(u,input.id);if(row.data.state==='cancelled')return this.safe(row);
  check(row.data.state==='pending','测试任务已结束，不能取消',409);
  row.data={...row.data,state:'cancelled',endedAt:this.now()};
  this.s.transaction(()=>{this.s.record('account-login',row.id,u.id,row.data);this.s.audit(u.id,'account.login.cancel',row.id,{})});return this.safe(row);
 }
 credential(input){
  const row=this.s.recordByID('account-login',identifier(input.id));check(row,'测试任务不存在',404);
  check(typeof input.nonce==='string'&&input.nonce.length<=100&&hash(input.nonce)===row.data.nonceHash,'测试链接无效',403);
  const current=this.refresh(row);check(current.data.state!=='revoked','账号权益已经失效，测试链接已撤销',403);return current;
 }
 context(input){return this.safe(this.credential(input))}
 complete(input){
  const row=this.credential(input);check(row.data.state==='pending','测试任务已结束或过期，不能重复提交',409);
  check(input.confirmTest===true&&['success','failure'].includes(input.outcome),'请明确选择本机模拟结果');
  row.data={...row.data,state:input.outcome==='success'?'completed':'failed',endedAt:this.now(),resultScope:'local-sandbox',detail:input.outcome==='success'?'本机测试流程完成，不代表第三方账号登录成功。':'已模拟登录失败，可返回业务中心创建新测试。'};
  this.s.transaction(()=>{this.s.record('account-login',row.id,row.owner,row.data);this.s.audit(row.owner,'account.login.finish',row.id,{outcome:input.outcome,testOnly:true});this.b.notice(row.owner,'本机账号测试任务已结束',row.data.detail)});
  return this.safe(row);
 }
}
