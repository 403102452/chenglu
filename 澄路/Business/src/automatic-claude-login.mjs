import {randomBytes} from 'node:crypto';
import {readFileSync,lstatSync} from 'node:fs';
import {join,isAbsolute} from 'node:path';
import {fileURLToPath} from 'node:url';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';
const run=promisify(execFile),need=(v,m,s=403)=>{if(!v)throw new Fault(s,m)};
const helper=fileURLToPath(new URL('./gmail-login-reader.py',import.meta.url));
function provider(folder){
 const path=join(folder,'automatic-login-provider.json');let value,st;
 try{st=lstatSync(path);value=JSON.parse(readFileSync(path,'utf8'))}catch{throw new Fault(503,'后台自动邮件登录尚未配置')}
 need(st.isFile()&&!st.isSymbolicLink()&&(st.mode&0o077)===0&&st.uid===process.getuid(),'自动收信配置权限不正确',503);
 need(value.enabled===true&&isAbsolute(value.python||'')&&isAbsolute(value.websiteRoot||''),'自动收信配置无效',503);
 return value;
}
export async function gmailReader(folder,email,since){
 const cfg=provider(folder);
 try{
  const {stdout}=await run(cfg.python,['-B',helper,cfg.websiteRoot,email,String(since)],{timeout:25000,maxBuffer:16384,encoding:'utf8'});
  const result=JSON.parse(stdout);need(result.email===email,'收件人不匹配',503);return result;
 }catch{throw new Fault(503,'Gmail 自动取件暂未完成，请稍后重试')}
}
// Only the bound device can mint a one-use capability for its assigned account.
// Gmail credentials remain server-side; the native login window receives only
// fresh recipient-scoped OTP/link values and never a sessionKey.
export class AutomaticClaudeLogin {
 constructor(b,handoff,secrets,{readMail=(email,since)=>gmailReader(b.s.folder,email,since),configured=()=>provider(b.s.folder)}={}){
  this.b=b;this.s=b.s;this.handoff=handoff;this.secrets=secrets;this.readMail=readMail;this.configured=configured;this.tickets=new Map();this.access=new Map();
 }
 clean(){const now=this.b.now();for(const m of [this.tickets,this.access])for(const [k,g] of m)if(g.expires<=now)m.delete(k)}
 async current(g){
  need(g.expires>this.b.now(),'登录授权已过期');
  const x=this.handoff.deviceScope(g.bearer,g.accountId),secret=this.s.decrypt(x.a.secret);
  need(x.device.id===g.deviceId&&x.license.id===g.licenseId&&hash(x.a.secret)===g.fingerprint&&secret.email===g.email&&secret.loginMode==='gmail_automatic','账号分配或登录资料已变化');
  need(await this.secrets.generation()===g.generation,'网络防护会话已变化');this.configured();return x;
 }
 async start(bearer,input){
  this.clean();this.configured();const x=this.handoff.deviceScope(bearer,input.accountId),secret=this.s.decrypt(x.a.secret);
  need(secret.loginMode==='gmail_automatic','此账号未启用自动邮件登录',409);
  const now=this.b.now();need(this.s.records('automatic-claude-login',x.u.id).filter(r=>r.data.created>now-3600000).length<10,'每小时最多发起10次自动登录',429);
  const generation=await this.secrets.generation();this.handoff.deviceScope(bearer,input.accountId);
  need(this.tickets.size+this.access.size<256,'登录请求过多',429);
  for(const m of [this.tickets,this.access])for(const [k,g] of m)if(g.accountId===x.a.id)m.delete(k);
  const ticket=randomBytes(32).toString('base64url'),id=randomBytes(16).toString('hex');
  const g={bearer,deviceId:x.device.id,licenseId:x.license.id,accountId:x.a.id,email:secret.email,owner:x.u.id,fingerprint:hash(x.a.secret),generation,since:Math.floor(now/1000),expires:Math.min(now+60000,x.license.expires??Infinity),id,state:'waiting_client',busy:false,lastMail:0};
  this.tickets.set(hash(ticket),g);this.s.record('automatic-claude-login',id,x.u.id,{accountId:x.a.id,deviceId:x.device.id,created:now,state:g.state,scope:'real-official-login'});
  return {ticket,expiresAt:g.expires,accountId:x.a.id};
 }
 mark(g,state){g.state=state;const r=this.s.recordByID('automatic-claude-login',g.id);this.s.record('automatic-claude-login',g.id,g.owner,{...r.data,state,updated:this.b.now()})}
 async claim(input){
  this.clean();need(typeof input.ticket==='string'&&/^[\w-]{43}$/.test(input.ticket),'登录票据无效');
  const k=hash(input.ticket),g=this.tickets.get(k);this.tickets.delete(k);need(g,'登录票据已使用或过期');const x=await this.current(g);
  const token=randomBytes(32).toString('base64url');g.expires=Math.min(this.b.now()+300000,x.license.expires??Infinity);this.access.set(hash(token),g);this.mark(g,'connecting');
  return {access_token:token,email:g.email,product_id:'claude',email_login:true,session_key:'',expires_at:Math.floor(g.expires/1000)};
 }
 async grant(token){this.clean();need(typeof token==='string'&&/^[\w-]{43}$/.test(token),'登录授权无效');const g=this.access.get(hash(token));need(g,'登录授权已失效');await this.current(g);need(this.access.get(hash(token))===g,'登录授权已由新请求替代');return g}
 async status(token){const g=await this.grant(token);if(g.state==='ready'){const x=await this.current(g);g.expires=Math.min(this.b.now()+300000,x.license.expires??Infinity)}return {valid:true,expires_at:Math.floor(g.expires/1000)}}
 async mail(token){
  const g=await this.grant(token);need(!['ready','cancelled','needs_operator'].includes(g.state),'本次登录取件已结束',409);
  need(!g.busy&&this.b.now()-g.lastMail>=5000,'请稍后重试',429);g.busy=true;g.lastMail=this.b.now();
  try{const r=await this.readMail(g.email,g.since);await this.current(g);need(this.access.get(hash(token))===g&&!['ready','cancelled','needs_operator'].includes(g.state),'登录授权已变化');
   need(r.email===g.email,'邮件收件人不匹配');const out={email:g.email};
   if(r.code||r.login_url){need(Number.isFinite(r.received_at)&&r.received_at>=g.since&&r.received_at<=this.b.now()/1000+5&&Number.isFinite(r.display_until)&&r.display_until>this.b.now()/1000,'邮件不属于本次登录');
    if(r.code)need(typeof r.code==='string'&&/^[0-9]{4,10}$/.test(r.code),'验证码格式不正确');
    if(r.login_url){let u;try{u=new URL(r.login_url)}catch{};need(u&&u.protocol==='https:'&&u.host==='claude.ai'&&!u.username&&!u.password&&['/magic-link','/login','/auth/verify','/auth/callback'].includes(u.pathname)&&(u.search||u.hash),'官方登录链接无效')}
    for(const k of ['code','login_url','received_at'])if(r[k]!==undefined)out[k]=r[k];out.display_until=Math.min(r.display_until,Math.floor(g.expires/1000),Math.floor(this.b.now()/1000)+60);
   }this.mark(g,'waiting_mail');return out;
  }finally{g.busy=false}
 }
 async report(token,input){const g=await this.grant(token);need(['ready','waiting_mail','needs_operator','cancelled'].includes(input.state),'登录状态不正确',400);
  need(g.state!=='ready'||input.state!=='waiting_mail','已登录会话不能重新取件',409);
  if(input.state==='ready')need(input.verified_email===g.email,'登录身份未匹配');this.mark(g,input.state);
  if(['cancelled','needs_operator'].includes(input.state))this.access.delete(hash(token));return {ok:true};
 }
}
