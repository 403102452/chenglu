import {randomUUID,generateKeyPairSync,createPublicKey,diffieHellman,hkdfSync,createDecipheriv} from 'node:crypto';
import {Fault} from './service.mjs';
import {validateProbeProxy} from './probe-ipqs.mjs';
const derPrefix=Buffer.from('302a300506032b656e032100','hex');
const info=Buffer.from('chenglu-screening-channel-v1');
const uuid=x=>typeof x==='string'&&/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(x);
function bytes(value,max){if(typeof value!=='string'||value.length>max*2||!/^[A-Za-z0-9+/]+={0,2}$/.test(value))throw new Fault(400,'加密通道消息无效');const b=Buffer.from(value,'base64');if(b.length>max||b.toString('base64')!==value)throw new Fault(400,'加密通道消息无效');return b}

// Only a signed ephemeral challenge may receive probe credentials. Loopback
// port ownership alone is not accepted as proof of the local gateway identity.
export class ScreeningChannel {
 constructor(b,coverage){this.b=b;this.coverage=coverage;this.pending=new Map()}
 start(input){
  if(!uuid(input?.nonce)||Object.keys(input).some(k=>k!=='nonce'))throw new Fault(400,'探测通道请求无效');
  const now=this.b.now();for(const [id,v] of this.pending)if(v.expiresAt<=now)this.pending.delete(id);
  if(this.pending.size>=32)throw new Fault(429,'探测通道繁忙，请稍后重试');
  const id=randomUUID(),keys=generateKeyPairSync('x25519'),expiresAt=now+30000;
  this.pending.set(id,{privateKey:keys.privateKey,expiresAt});
  return this.b.s.signed({schema:1,topic:'screening-channel',mode:'local-sandbox',id,nonce:input.nonce,issuedAt:now,expiresAt,publicKey:keys.publicKey.export({type:'spki',format:'der'}).subarray(12).toString('base64')});
 }
 async finish(input,{signal}={}){
  if(!uuid(input?.id)||Object.keys(input).some(k=>!['id','publicKey','box'].includes(k)))throw new Fault(400,'探测通道消息无效');
  const state=this.pending.get(input.id);this.pending.delete(input.id);
  if(!state||state.expiresAt<=this.b.now())throw new Fault(409,'探测通道已过期或已使用');
  let shared,key,plaintext;
  try{
   const peer=bytes(input.publicKey,32),box=bytes(input.box,8192);
   if(peer.length!==32||box.length<29)throw Error();
   shared=diffieHellman({privateKey:state.privateKey,publicKey:createPublicKey({key:Buffer.concat([derPrefix,peer]),format:'der',type:'spki'})});
   key=Buffer.from(hkdfSync('sha256',shared,Buffer.from(input.id),info,32));
   const decipher=createDecipheriv('aes-256-gcm',key,box.subarray(0,12));decipher.setAAD(Buffer.from(input.id));decipher.setAuthTag(box.subarray(-16));
   plaintext=Buffer.concat([decipher.update(box.subarray(12,-16)),decipher.final()]);
   const payload=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(plaintext));
   if(!payload||Array.isArray(payload)||Object.keys(payload).some(k=>!['deviceToken','ip','sourceDigest','reportId','proxy'].includes(k))||!(/^[A-Za-z0-9_-]{32,200}$/).test(payload.deviceToken||''))throw Error();
   const proxy=validateProbeProxy(payload.proxy);
   return await this.coverage.screen(payload.deviceToken,{ip:payload.ip,sourceDigest:payload.sourceDigest,reportId:payload.reportId},{probeProxy:proxy,signal});
  }catch(error){if(error instanceof Fault)throw error;throw new Fault(400,'探测通道无法验证，请重新开始')}
  finally{shared?.fill(0);key?.fill(0);plaintext?.fill(0)}
 }
}
