import {randomUUID,randomBytes} from 'node:crypto';
import {performance} from 'node:perf_hooks';
import {hash} from './store.mjs';
import {readFileSync} from 'node:fs';
import {join,dirname} from 'node:path';
import {Fault} from './service.mjs';
const need=(ok,message,status=400)=>{if(!ok)throw new Fault(status,message)};
export function officialLoginURL(value){
 let url;try{url=new URL(value)}catch{}
 need(typeof value==='string'&&value.length<=8192&&url?.protocol==='https:'&&url.hostname==='claude.ai'&&!url.port&&!url.username&&!url.password&&!/[\r\n]/.test(value),'只接受 Claude 官方邮件中的 https://claude.ai 登录链接');
 return url.href;
}
export function allowsMagicLink(value,kind){
 try{if(typeof value!=='string'||value.length>4096||/[\x00-\x20\x7f\\]/.test(value)||/[\x00-\x1f\x7f\\]/.test(decodeURIComponent(value)))return false;const u=new URL(value);if(!value.startsWith('https://claude.ai/')||u.protocol!=='https:'||u.host!=='claude.ai'||u.username||u.password||u.port)return false;const p=kind==='invite'?['/join']:kind==='login'?['/magic-link']:['/magic-link','/join'];return p.some(x=>u.pathname===x||u.pathname.startsWith(x+'/'))}catch{return false}
}
// This transfers a provider-issued email link. It never exchanges a session
// cookie for an OAuth token or manufactures an Anthropic authentication link.
export class ClaudeHandoff {
 constructor(b,secrets,{deviceID=()=>readFileSync(join(dirname(b.s.folder),'business-device-id'),'utf8').trim()}={}){this.b=b;this.s=b.s;this.secrets=secrets;this.deviceID=deviceID;this.watchers=new Map()}
 bound(u,a){let id;try{id=this.deviceID()}catch{};const d=id?this.s.get('SELECT * FROM devices WHERE id=? AND revoked=0',id):null;need(d&&d.user_id===u.id&&d.license_id===a.license_id,'请在此账号授权绑定的澄路客户端中登录 Claude；当前设备未绑定或已撤销',403);return d}
 account(u,id){this.b.reconcileRenewals(u.id);const a=this.b.owner(u,this.s.get('SELECT * FROM inventory WHERE id=?',id));need(a.state==='assigned'&&a.kind==='claude-session'&&this.b.licenseActive(this.s.get('SELECT * FROM licenses WHERE id=?',a.license_id)),'Claude 账号尚未交付或权益已失效',403);return a}
 state(row){
  if(!['requested','ready'].includes(row.data.state))return row;
  const a=this.s.get('SELECT * FROM inventory WHERE id=?',row.data.accountId),u=this.s.get('SELECT * FROM users WHERE id=?',row.owner);
  const device=this.s.get('SELECT * FROM devices WHERE id=?',row.data.deviceId||'');
  const valid=device&&!device.revoked&&device.token_hash===row.data.deviceFingerprint&&device.license_id===row.data.licenseId&&u&&!u.disabled&&a?.user_id===row.owner&&a.state==='assigned'&&a.license_id===row.data.licenseId&&hash(a.secret)===row.data.fingerprint&&this.b.licenseActive(this.s.get('SELECT * FROM licenses WHERE id=?',a.license_id));
  const state=!valid?'revoked':row.data.expiresAt<=this.b.now()?'expired':null;
  if(state){row.data={...row.data,state,secret:null};this.s.record('claude-handoff',row.id,row.owner,row.data)}return row;
 }
 safe(row){const {secret,fingerprint,deviceFingerprint,...data}=this.state(row).data;return {id:row.id,...data,loginVerified:false}}
 list(u,admin=false){if(admin)this.b.admin(u);return this.s.records('claude-handoff',admin?undefined:u.id).map(r=>this.safe(r)).sort((a,b)=>b.createdAt-a.createdAt).slice(0,100)}
 rotate(admin,input){
  this.b.admin(admin);this.b.reauthenticate(admin,input.password);const a=this.s.get('SELECT * FROM inventory WHERE id=?',input.accountId);
  need(a&&a.kind==='claude-session'&&['available','assigned'].includes(a.state),'此库存不可更新凭据',409);
  need(typeof input.sessionKey==='string'&&input.sessionKey.length>=20&&input.sessionKey.length<=8192&&!/[\s\x00]/.test(input.sessionKey),'Session Key 格式不正确');
  const old=this.s.decrypt(a.secret);need(input.sessionKey!==old.sessionKey,'请提供已在 Claude 更新的凭据');
  this.s.transaction(()=>{this.s.run('UPDATE inventory SET secret=? WHERE id=?',this.s.encrypt({email:old.email,sessionKey:input.sessionKey,inviteEnabled:old.inviteEnabled===true}),a.id);for(const r of this.s.records('claude-handoff').filter(r=>r.data.accountId===a.id))this.state(r);this.s.audit(admin.id,'claude.credentials.rotate',a.id,{});if(a.user_id)this.b.notice(a.user_id,'Claude 交付凭据已更新','旧邮件链接及凭据查看会话已失效，请重新查看。澄路无法替代 Claude 撤销旧会话，请管理员在官方端核验。')});return {ok:true};
 }
 async request(u,input){
  await this.secrets.generation();
  this.b.requireAgreement(u);const a=this.account(u,input.accountId),device=this.bound(u,a);
  const existing=this.s.records('claude-handoff',u.id).map(r=>this.state(r)).find(r=>r.data.accountId===a.id&&['requested','ready'].includes(r.data.state));if(existing)return this.safe(existing);
  need(this.s.records('claude-handoff',u.id).filter(r=>r.data.createdAt>this.b.now()-3600000).length<10,'请求过于频繁，请稍后重试',429);
  const id=randomUUID(),data={accountId:a.id,label:a.label,licenseId:a.license_id,deviceId:device.id,deviceFingerprint:device.token_hash,fingerprint:hash(a.secret),state:'requested',createdAt:this.b.now(),expiresAt:this.b.now()+15*60000};
  this.s.transaction(()=>{this.s.record('claude-handoff',id,u.id,data);this.s.audit(u.id,'claude.handoff.request',id,{accountId:a.id})});return this.safe({id,owner:u.id,data});
 }
 supply(admin,input){
  this.b.admin(admin);this.b.reauthenticate(admin,input.password);need(input.fromOfficialEmail===true,'请确认链接由 Claude 发往该账号注册邮箱');
  const row=this.s.recordByID('claude-handoff',input.id);need(row,'登录请求不存在',404);this.state(row);need(row.data.state==='requested','请求已过期、已撤销或已交付',409);
  const url=officialLoginURL(input.url),a=this.s.get('SELECT * FROM inventory WHERE id=?',row.data.accountId),credentials=this.s.decrypt(a.secret);
  let decoded;try{decoded=decodeURIComponent(url)}catch{throw new Fault(400,'链接编码无效')}
  need(!url.includes(credentials.sessionKey)&&!decoded.includes(credentials.sessionKey),'不能把 Session Key 放入登录链接');
  need(Number.isInteger(input.validMinutes)&&input.validMinutes>=1&&input.validMinutes<=10,'交付有效期须为1–10分钟，且不得超过邮件注明的剩余有效期');
  row.data={...row.data,state:'ready',expiresAt:Math.min(row.data.expiresAt,this.b.now()+input.validMinutes*60000),secret:this.s.encrypt({url})};
  this.s.transaction(()=>{this.s.record('claude-handoff',row.id,row.owner,row.data);this.s.audit(admin.id,'claude.handoff.supply',row.id,{});this.b.notice(row.owner,'Claude 邮件登录链接已准备','请在有效期内开启全机防护，从账号交付页面前往 Claude。平台可能要求在发起设备上输入邮件验证码。')});return this.safe(row);
 }
 async open(bearer,input,watch=null){
  const first=this.secrets.entitled(bearer,input.accountId);if(!watch)this.b.reauthenticate(first.u,input.password);this.account(first.u,input.accountId);this.bound(first.u,first.account);
  const generation=await this.secrets.generation();const current=this.secrets.entitled(bearer,input.accountId);if(watch)need(generation===watch.generation&&watch.session===hash(bearer)&&watch.expiresAt>this.b.now()&&watch.deadline>performance.now(),'等待登录已失效',403);this.account(current.u,input.accountId);this.bound(current.u,current.account);
  need(current.account.secret===first.account.secret&&current.license.id===first.license.id,'交付已变化，请刷新后重试',409);
  const target=input.target;need(['web','desktop','email-link'].includes(target),'跳转目标无效');
  let simulated=false;let url=target==='desktop'?'claude://claude.ai/new':'https://claude.ai/login';
  if(target==='email-link'){
   const row=this.s.recordByID('claude-handoff',input.id);need(row&&row.owner===current.u.id&&row.data.accountId===input.accountId,'无权访问登录请求',403);this.state(row);need(row.data.state==='ready','链接已过期、已使用或已撤销',409);
   simulated=row.data.simulated===true;url=simulated?'/claude-login-simulation':officialLoginURL(this.s.decrypt(row.data.secret).url);
   this.s.transaction(()=>{this.s.record('claude-handoff',row.id,row.owner,{...row.data,state:'opened',secret:null,openedAt:this.b.now()});this.s.audit(current.u.id,'claude.handoff.open',row.id,{target,generation})});
  }else this.s.audit(current.u.id,'claude.handoff.open',input.accountId,{target,generation});
  return {url,target,simulated,loginVerified:false,expiresAt:this.b.now()+30000,notice:'仅打开 Claude；官方端可能要求邮箱验证码或重新登录，澄路无法确认登录成功。'};
 }
 // Adapters call receive() in-process after authenticating the mailbox provider.
 // Never trust message headers or a client-supplied recipient as proof of delivery.
 receive(message,{trustedProvider=false,simulated=false}={}){
  need(trustedProvider===true||simulated===true,'收信来源未经认证',403);
  need(typeof message.id==='string'&&message.id.length>0&&message.id.length<=200,'邮件标识无效');
  const receiptID=hash((simulated?'simulation:':'provider:')+message.id);
  if(this.s.recordByID('claude-mail-receipt',receiptID))return {duplicate:true};
  const row=this.s.recordByID('claude-handoff',message.requestId);need(row,'登录请求不存在',404);this.state(row);need(row.data.state==='requested','请求已结束或已交付',409);
  const credentials=this.s.decrypt(this.s.get('SELECT secret FROM inventory WHERE id=?',row.data.accountId).secret);
  need(typeof message.recipient==='string'&&message.recipient.toLowerCase()===credentials.email,'收件人不匹配',403);
  need(Number.isFinite(message.receivedAt)&&message.receivedAt>=row.data.createdAt&&message.receivedAt<=this.b.now()+5000&&this.b.now()-message.receivedAt<=300000,'邮件不属于当前请求或已过期');
  need(Number.isFinite(message.expiresAt)&&message.expiresAt>this.b.now()&&message.expiresAt<=message.receivedAt+600000,'邮件有效期无效');
  const url=simulated?null:officialLoginURL(message.url);let decoded;try{decoded=url&&decodeURIComponent(url)}catch{throw new Fault(400,'链接编码无效')}
  need(!url||(!url.includes(credentials.sessionKey)&&!decoded.includes(credentials.sessionKey)),'不能把 Session Key 放入登录链接');
  this.s.transaction(()=>{
   this.s.record('claude-handoff',row.id,row.owner,{...row.data,state:'ready',simulated,secret:url?this.s.encrypt({url}):null,expiresAt:Math.min(row.data.expiresAt,message.expiresAt)});
   this.s.record('claude-mail-receipt',receiptID,row.owner,{requestId:row.id,receivedAt:message.receivedAt,simulated});
   this.s.audit(null,'claude.mail.received',row.id,{simulated});
  });return this.safe(this.s.recordByID('claude-handoff',row.id));
 }
 simulate(admin,input){
  this.b.admin(admin);need(input.confirmTest===true,'请确认仅模拟收信');const row=this.s.recordByID('claude-handoff',input.id);need(row,'请求不存在',404);
  const account=this.s.get('SELECT secret FROM inventory WHERE id=?',row.data.accountId),recipient=this.s.decrypt(account.secret).email;
  return this.receive({id:randomUUID(),requestId:row.id,recipient,receivedAt:this.b.now(),expiresAt:this.b.now()+300000},{simulated:true});
 }
 deviceScope(bearer,accountId){
  const known=this.s.get("SELECT d.revoked,u.disabled FROM devices d JOIN users u ON u.id=d.user_id WHERE d.token_hash=?",hash(bearer||""));need(!known||(!known.revoked&&!known.disabled),"客户或设备已停用",403);
  const {device,license}=this.b.deviceAuth(bearer),u=this.s.get('SELECT * FROM users WHERE id=?',device.user_id);
  const order=this.s.get('SELECT * FROM orders WHERE id=?',license.order_id);
  need(order&&['paid','fulfilled','completed'].includes(order.state)&&!this.s.records('refund',u.id).some(r=>r.data.orderId===order.id&&['pending','revoking','approved'].includes(r.data.state)),'订单未支付或正在退款',403);
  if(accountId){const a=this.account(u,accountId);need(a.license_id===license.id,'账号不属于本设备授权',403);return {device,license,u,a}}
  return {device,license,u};
 }
 deviceAccounts(bearer){
  const {license,u}=this.deviceScope(bearer);
  const current=this.s.all('SELECT * FROM inventory WHERE user_id=? AND license_id=? AND kind=?',u.id,license.id,'claude-session').map(a=>{
   const secret=this.s.decrypt(a.secret);return {id:a.id,label:a.label,email:secret.email,tier:secret.tier||'Claude',state:a.state,expiresAt:license.expires,hasInvite:a.state==='assigned'&&secret.inviteEnabled===true,loginMode:secret.loginMode||'magic_link'};
  });
  const retired=this.s.records('native-account-history',u.id).filter(r=>r.data.licenseId===license.id&&r.data.retiredAt>this.b.now()-30*86400000).map(r=>r.data.card);
  return {accounts:[...current,...retired.filter(a=>!current.some(c=>c.id===a.id))]};
 }
 deviceStart(bearer,input){
  const {device,license,u,a}=this.deviceScope(bearer,input.accountId);need(['login','invite'].includes(input.kind),'登录类型无效');
  need(this.s.decrypt(a.secret).loginMode!=='gmail_automatic','请使用自动邮件登录入口',409);
  const now=this.b.now();need(this.s.records('claude-handoff').filter(r=>r.data.deviceId===device.id&&r.data.createdAt>now-3600000).length<10,'每设备每小时最多等待 10 次',429);
  const id=randomUUID(),email=this.s.decrypt(a.secret).email;
  this.s.transaction(()=>{
   for(const r of this.s.records('claude-handoff').filter(r=>r.data.accountId===a.id&&['requested','ready'].includes(r.data.state)))this.s.record('claude-handoff',r.id,r.owner,{...r.data,state:'revoked',secret:null});
   this.s.record('claude-handoff',id,u.id,{accountId:a.id,label:a.label,licenseId:license.id,deviceId:device.id,deviceFingerprint:device.token_hash,fingerprint:hash(a.secret),native:true,kind:input.kind,state:'requested',createdAt:now,expiresAt:Math.min(now+120000,license.expires??Infinity)});
  });return {requestId:id,email,loginURL:'https://claude.ai/login',expiresAt:Math.min(now+120000,license.expires??Infinity)};
 }
 deviceRequest(bearer,input){
  const scope=this.deviceScope(bearer),row=this.s.recordByID('claude-handoff',input.requestId||'');
  need(row&&row.data.native&&row.owner===scope.u.id&&row.data.deviceId===scope.device.id&&row.data.deviceFingerprint===scope.device.token_hash,'等待不属于此设备',403);
  this.deviceScope(bearer,row.data.accountId);this.state(row);return row;
 }
 deviceCancel(bearer,input){const row=this.deviceRequest(bearer,input);if(['requested','ready'].includes(row.data.state))this.s.record('claude-handoff',row.id,row.owner,{...row.data,state:'revoked',secret:null});return {state:'ended'}}
 devicePoll(bearer,input){
  const row=this.deviceRequest(bearer,input);
  if(!['requested','ready'].includes(row.data.state))return {state:'ended'};
  if(row.data.state==='requested')return {state:'waiting',remainingSeconds:Math.max(0,Math.ceil((row.data.expiresAt-this.b.now())/1000))};
  if(row.data.simulated){this.s.record('claude-handoff',row.id,row.owner,{...row.data,state:'delivered',secret:null});return {state:'simulated',message:'模拟收信完成；未打开 Claude 或创建真实登录会话。'}}
  const url=this.s.decrypt(row.data.secret).url;need(allowsMagicLink(url,row.data.kind),'官方登录链接未通过校验',403);
  this.s.record('claude-handoff',row.id,row.owner,{...row.data,state:'delivered',secret:null});return {state:'ready',url};
 }
 deviceWebStart(bearer,input,origin){
  const {device,license,u}=this.deviceScope(bearer);need(['orders','tickets','renew'].includes(input.target),'仅允许订单、续费和工单');
  const token=randomBytes(32).toString('base64url'),expiresAt=this.b.now()+60000;
  this.s.record('device-web-ticket',hash(token),u.id,{deviceId:device.id,licenseId:license.id,deviceFingerprint:device.token_hash,target:input.target,expiresAt,consumed:false});
  return {url:origin+'/device-login.html#ticket='+token,expiresAt};
 }
 deviceWebConsume(input){
  need(typeof input.ticket==='string'&&input.ticket.length<=100,'票据无效',403);const r=this.s.recordByID('device-web-ticket',hash(input.ticket));
  need(r&&!r.data.consumed&&r.data.expiresAt>this.b.now(),'票据已使用或过期',403);
  const d=this.s.get('SELECT * FROM devices WHERE id=?',r.data.deviceId),u=this.s.get('SELECT * FROM users WHERE id=?',r.owner),l=d&&this.s.get('SELECT * FROM licenses WHERE id=?',d.license_id),order=l&&this.s.get('SELECT * FROM orders WHERE id=?',l.order_id);
  need(d&&!d.revoked&&d.token_hash===r.data.deviceFingerprint&&d.license_id===r.data.licenseId&&u&&!u.disabled&&l&&l.user_id===u.id&&this.b.licenseActive(l)&&['paid','fulfilled','completed'].includes(order?.state)&&!this.s.records('refund',u.id).some(r=>r.data.orderId===order.id&&['pending','revoking','approved'].includes(r.data.state)),'设备权益已失效',403);
  need(this.b.machineBinding(l.id)?.data.installation===d.installation,'设备绑定已改变',403);
  const token=randomBytes(32).toString('base64url');this.s.transaction(()=>{this.s.record('device-web-ticket',r.id,r.owner,{...r.data,consumed:true});this.s.run('INSERT INTO sessions VALUES(?,?,?)',hash(token),u.id,this.b.now()+86400000)});
  return {token,target:r.data.target==='renew'?'orders':r.data.target};
 }
 cleanupWatchers(){for(const [k,w] of this.watchers)if(w.expiresAt<=this.b.now()||w.deadline<=performance.now()||this.b.now()<w.createdAt-1000)this.watchers.delete(k)}
 async watch(bearer,input){
  this.cleanupWatchers();const first=this.secrets.entitled(bearer,input.accountId);this.b.reauthenticate(first.u,input.password);
  const row=await this.request(first.u,input);this.secrets.entitled(bearer,input.accountId);
  const generation=await this.secrets.generation();this.secrets.entitled(bearer,input.accountId);
  need(this.watchers.size<128,'等待会话过多',429);const token=randomBytes(32).toString('base64url'),now=this.b.now();
  for(const [k,w] of this.watchers)if(w.session===hash(bearer))this.watchers.delete(k);
  this.watchers.set(hash(token),{id:row.id,accountId:input.accountId,session:hash(bearer),generation,createdAt:now,expiresAt:now+300000,deadline:performance.now()+300000});
  return {watchToken:token,id:row.id,expiresAt:now+300000};
 }
 async poll(bearer,input){
  this.cleanupWatchers();const key=hash(input.watchToken||''),w=this.watchers.get(key);need(w&&w.session===hash(bearer),'等待会话已结束，请重新开始',403);
  try{
   const first=this.secrets.entitled(bearer,w.accountId);this.bound(first.u,first.account);
   const generation=await this.secrets.generation();this.cleanupWatchers();need(this.watchers.get(key)===w&&generation===w.generation,'防护会话已变化，请重新开始',403);
   const current=this.secrets.entitled(bearer,w.accountId);this.bound(current.u,current.account);
   const row=this.state(this.s.recordByID('claude-handoff',w.id));need(['requested','ready'].includes(row.data.state),'登录请求已结束',409);
   if(row.data.state==='requested')return {state:'waiting',expiresAt:w.expiresAt};
   this.watchers.delete(key);return {state:'ready',...await this.open(bearer,{id:w.id,accountId:w.accountId,target:'email-link'},w)};
  }catch(e){this.watchers.delete(key);throw e}
 }
 cancel(u,input){const row=this.s.recordByID('claude-handoff',input.id);need(row&&(row.owner===u.id||u.role==='admin'),'请求不存在',404);this.state(row);need(['requested','ready'].includes(row.data.state),'请求已结束',409);row.data={...row.data,state:'revoked',secret:null};this.s.record('claude-handoff',row.id,row.owner,row.data);this.s.audit(u.id,'claude.handoff.revoke',row.id,{});return this.safe(row)}
}
