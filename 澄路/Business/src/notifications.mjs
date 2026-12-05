import {networkNoticeFeed} from './network-notices.mjs';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';
const need=(ok,message,status=400)=>{if(!ok)throw new Fault(status,message)};
// This read-only scope deliberately survives natural licence expiry. It never
// returns proxy configuration, account secrets, ticket text or attachments.
export function deviceNotifications(b,secret,input){
  need(typeof secret==='string'&&secret.length>=32&&secret.length<=200,'设备凭据无效',401);
  const d=b.s.get('SELECT d.* FROM devices d JOIN users u ON u.id=d.user_id WHERE d.token_hash=? AND d.revoked=0 AND u.disabled=0',hash(secret));
  need(d,'设备凭据无效',401);
  need(typeof input.nonce==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(input.nonce),'通知请求标识无效');
  const after=input.after??null;need(after===null||Number.isSafeInteger(after)&&after>=0,'通知游标无效');
  b.reconcileRenewals(d.user_id);
  const license=b.s.get('SELECT l.* FROM licenses l JOIN devices d ON d.license_id=l.id WHERE d.id=?',d.id);
  const latest=b.s.get("SELECT COALESCE(MAX(rowid),0) AS n FROM records WHERE kind='notice' AND owner=? AND json_extract(data,'$.kind')='ticket_reply'",d.user_id).n;
  const reset=after!==null&&after>latest;
  const rows=after===null||reset?[]:b.s.all("SELECT rowid AS sequence,id FROM records WHERE kind='notice' AND owner=? AND json_extract(data,'$.kind')='ticket_reply' AND rowid>? ORDER BY rowid LIMIT 100",d.user_id,after);
  const next=after===null||reset?latest:rows.at(-1)?.sequence??after;
  return b.s.signed({schema:1,topic:'device-notifications',mode:'local-sandbox',deviceId:d.id,nonce:input.nonce,issuedAt:b.now(),expiresAt:b.now()+60000,latestSequence:latest,nextSequence:next,reset,
    network:networkNoticeFeed(b,d.user_id,input.afterNetwork??null),
    items:rows.map(r=>({id:r.id,sequence:r.sequence,kind:'ticket_reply'})),
    unreadCount:b.messages({id:d.user_id}).filter(m=>!m.read).length,
    license:license?{id:license.id,expiresAt:license.expires,active:license.state==='active'}:null});
}
