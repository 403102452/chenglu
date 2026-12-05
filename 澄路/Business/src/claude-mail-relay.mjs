import {createHmac,randomBytes,timingSafeEqual} from 'node:crypto';
import {Fault} from './service.mjs';

export const mailRelayPath='/api/integrations/claude-mail';
const need=(ok,message,status=400)=>{if(!ok)throw new Fault(status,message)};
export const mailRelaySigningInput=(timestamp,raw)=>`chenglu-mail-v1\nPOST\n${mailRelayPath}\n${timestamp}\n${raw}`;

// A local, authenticated relay boundary, not an IMAP client or a provider's
// webhook parser. The relay must independently authenticate the mailbox source.
export class ClaudeMailRelay {
 constructor(b,handoff){this.b=b;this.s=b.s;this.handoff=handoff}
 config(){return this.s.recordByID('claude-mail-relay-settings','claude-mail-relay-settings')?.data}
 status(admin){this.b.admin(admin);const c=this.config();return {enabled:!!c?.secret,protocol:'chenglu-mail-v1',path:mailRelayPath,revision:c?.revision||0,providerConnected:false}}
 configure(admin,input){
  this.b.admin(admin);this.b.reauthenticate(admin,input.password);
  need(typeof input.enabled==='boolean','请明确启用或关闭邮件接入口');
  const c=this.config(),key=input.enabled?randomBytes(32).toString('hex'):null,revision=(c?.revision||0)+1;
  this.s.transaction(()=>{
   this.s.record('claude-mail-relay-settings','claude-mail-relay-settings',null,{secret:key?this.s.encrypt(key):null,revision});
   // Disabling or rotating the relay also revokes links it has not yet delivered.
   for(const row of this.s.records('claude-handoff'))if(row.data.relayRevision&&row.data.state==='ready')this.s.record('claude-handoff',row.id,row.owner,{...row.data,state:'revoked',secret:null});
   this.s.audit(admin.id,'claude.mail-relay.configure',null,{enabled:!!key,revision});
  });
  return {...this.status(admin),...(key?{sharedSecret:key}: {})};
 }
 receive(raw,headers){
  need(headers.origin===undefined,'邮件接入口不接受浏览器来源请求',403);
  const c=this.config();need(c?.secret,'邮件接入口尚未启用',503);
  need(typeof raw==='string'&&Buffer.byteLength(raw)<=16384,'邮件消息过大',413);
  const timestamp=headers['x-chenglu-mail-timestamp'],signature=headers['x-chenglu-mail-signature'];
  need(typeof timestamp==='string'&&/^\d{10}$/.test(timestamp)&&Math.abs(this.b.now()-Number(timestamp)*1000)<=60000,'邮件签名时间无效或过期',403);
  need(typeof signature==='string'&&/^[a-f0-9]{64}$/.test(signature),'邮件签名无效',403);
  const key=this.s.decrypt(c.secret),expected=createHmac('sha256',Buffer.from(key,'hex')).update(mailRelaySigningInput(timestamp,raw)).digest();
  need(timingSafeEqual(expected,Buffer.from(signature,'hex')),'邮件签名无效',403);
  let message;try{message=JSON.parse(raw)}catch{throw new Fault(400,'邮件JSON格式不正确')}
  need(message&&typeof message==='object'&&!Array.isArray(message),'需要邮件JSON对象');
  const fields=['id','requestId','recipient','receivedAt','expiresAt','url'];
  need(Object.keys(message).every(k=>fields.includes(k)),'邮件字段不受支持');
  // Do not disclose account/device identifiers or the link in the response.
  return this.s.transaction(()=>{
   const result=this.handoff.receive(message,{trustedProvider:true});
   if(!result.duplicate){const row=this.s.recordByID('claude-handoff',message.requestId);this.s.record('claude-handoff',row.id,row.owner,{...row.data,relayRevision:c.revision})}
   return {accepted:true,duplicate:result.duplicate===true};
  });
 }
}
