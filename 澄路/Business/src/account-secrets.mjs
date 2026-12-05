import {randomBytes} from 'node:crypto';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
import {fileURLToPath} from 'node:url';
import {isIPv4} from 'node:net';
import {performance} from 'node:perf_hooks';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';
import {totp} from './totp.mjs';
const run=promisify(execFile),check=(ok,message,status=403)=>{if(!ok)throw new Fault(status,message)};
const cli=fileURLToPath(new URL('../../../MacOS/ChengluCLI',import.meta.url));
export async function readNativeProtection(){
 // Only the shipped sibling CLI; no request/env-supplied executable or shell.
 if(process.platform!=='darwin')throw new Error('Native protection unavailable');
 const {stdout}=await run(cli,['status'],{timeout:2500,maxBuffer:16384,encoding:'utf8'});
 return JSON.parse(stdout);
}
export function protectedGeneration(status,now,uid=process.getuid?.()){
 const conflictChecked=(status?.networkConflictCheckedAt+978307200)*1000;
 check(Array.isArray(status?.networkConflicts)&&status.networkConflicts.length===0&&Number.isFinite(conflictChecked)&&conflictChecked<=now+5000&&now-conflictChecked<=10000,'检测到其他 VPN/代理或冲突检查失效，禁止查看凭据和登录 Claude');
 const checked=(status?.checkedAt+978307200)*1000; // Swift Date reference epoch: 2001-01-01.
 check(status?.phase==='protected'&&status.mode==='protected'&&status.owner===uid&&status.firewallLoaded===true&&status.ipv6Blocked===true&&status.dnsApplied===true&&Number.isFinite(checked)&&checked<=now+5000&&now-checked<=90000&&isIPv4(status.exitIPv4||'')&&typeof status.generation==='string'&&/^[0-9a-f-]{36}$/i.test(status.generation),'防护未就绪、已暂停或状态过期，登录信息已收起');
 return status.generation;
}
export class AccountSecrets {
 constructor(business,{protection=readNativeProtection,monotonic=()=>performance.now()}={}){this.b=business;this.s=business.s;this.protection=protection;this.monotonic=monotonic;this.grants=new Map()}
 cleanup(){const now=this.b.now(),tick=this.monotonic();for(const [key,r] of this.grants)if(r.expiresAt<=now||r.deadline<=tick||now<r.createdAt-1000)this.grants.delete(key)}
 entitled(bearer,accountId){
  const u=this.b.auth(bearer);this.b.reconcileRenewals(u.id);
  const account=this.b.owner(u,this.s.get('SELECT * FROM inventory WHERE id=?',accountId)),license=this.s.get('SELECT * FROM licenses WHERE id=?',account.license_id);
  check(account.state==='assigned'&&this.b.licenseActive(license),'账号未交付、已到期或已撤销');
  return {u,account,license};
 }
 async generation(){try{return protectedGeneration(await this.protection(),this.b.now())}catch(error){if(error instanceof Fault)throw error;throw new Fault(403,'无法确认当前系统防护，登录信息已收起；请开启防护后重试。')}}
 async reveal(bearer,input){
  this.cleanup();const first=this.entitled(bearer,input.accountId);this.b.reauthenticate(first.u,input.password);
  const generation=await this.generation();
  // State may have changed while awaiting the native check.
  const {u,account,license}=this.entitled(bearer,input.accountId);check(account.secret===first.account.secret&&license.id===first.license.id,'账号交付已变化，请重新查看');
  check(this.grants.size<512,'查看会话过多，请稍后重试',429);
  const secret=this.s.decrypt(account.secret),now=this.b.now(),viewToken=randomBytes(32).toString('base64url');
  const data={owner:u.id,session:hash(bearer),accountId:account.id,licenseId:license.id,fingerprint:hash(account.secret),generation,createdAt:now,expiresAt:Math.min(now+300000,license.expires??Infinity),deadline:this.monotonic()+300000};
  // One active view per login session. A new view invalidates any older tab.
  for(const [key,r] of this.grants)if(r.session===data.session)this.grants.delete(key);
  this.grants.set(hash(viewToken),data);this.s.audit(u.id,'account.reveal',account.id,{testOnly:true});
  const fields=account.kind==='claude-session'?{email:secret.email,sessionKey:secret.sessionKey,kind:'claude-session'}:{username:secret.username,password:secret.password,auxEmail:secret.auxEmail||'',auxPassword:secret.auxPassword||'',otp:secret.totpSecret?totp(secret.totpSecret,now):null};
  return {accountId:account.id,viewToken,viewExpiresAt:data.expiresAt,serverTime:now,...fields,testOnly:true};
 }
 async refresh(bearer,input){
  this.cleanup();const key=hash(typeof input.viewToken==='string'?input.viewToken:''),r=this.grants.get(key);
  check(r&&r.session===hash(bearer)&&r.accountId===input.accountId,'查看已过期或已收起，请重新确认身份');
  try{
   const generation=await this.generation();this.cleanup();check(this.grants.get(key)===r&&generation===r.generation,'防护会话已变化，请重新查看');
   const {u,account,license}=this.entitled(bearer,r.accountId);check(u.id===r.owner&&license.id===r.licenseId&&hash(account.secret)===r.fingerprint,'账号交付已变化，请重新查看');
   const secret=this.s.decrypt(account.secret),now=this.b.now();
   return {accountId:r.accountId,viewExpiresAt:Math.min(r.expiresAt,license.expires??Infinity),serverTime:now,otp:secret.totpSecret?totp(secret.totpSecret,now):null,testOnly:true};
  }catch(error){this.grants.delete(key);throw error}
 }
 hide(bearer,input){const key=hash(typeof input.viewToken==='string'?input.viewToken:''),r=this.grants.get(key);if(r&&r.session===hash(bearer))this.grants.delete(key);return {ok:true}}
}
