import {hash} from './store.mjs';
import {Fault} from './service.mjs';

// Called only after an authenticated, policy-matched executor receipt is saved.
// Notification failures must not revoke an otherwise healthy access lease.
export function recordQuotaNotice(b,row,value){
 const p=value.policy,u=value.usage,now=b.now(),l=b.s.get('SELECT * FROM licenses WHERE id=?',row.data.licenseId);
 if(row.data.cancelled||!l||l.user_id!==row.owner||!value.enabled||!value.effective||!Number.isSafeInteger(p?.monthlyBytes)||p.monthlyBytes<1||!['notify','suspend'].includes(p.overage)||u?.period!==new Date(now).toISOString().slice(0,7)||!Number.isSafeInteger(value.measuredAt)||Math.abs(now-value.measuredAt)>=10000)return;
 if(!['uploadBytes','downloadBytes'].every(k=>Number.isSafeInteger(u[k])&&u[k]>=0)||BigInt(u.uploadBytes)+BigInt(u.downloadBytes)<BigInt(p.monthlyBytes))return;
 const key='network-quota:'+hash(JSON.stringify([row.id,u.period,p.monthlyBytes,p.overage]));
 b.s.transaction(()=>{
  if(b.s.recordByID('network-quota-marker',key))return;
  const notice=b.notice(row.owner,'自营线路本期用量已达额度',`${u.period}（UTC）自营线路达到 ${p.monthlyBytes} 字节额度。${p.overage==='notify'?'按已购买条款继续接入。':'按已购买条款暂停该自营线路接入。'}请在自营网络查看最新回执；不影响其他用户和自带线路。`,'network_quota');
  b.s.record('network-quota-marker',key,row.owner,{noticeId:notice.id,jobId:row.id,period:u.period,quotaBytes:p.monthlyBytes,overage:p.overage});
 });
}
export function networkNoticeFeed(b,owner,after=null){
 if(after!==null&&(!Number.isSafeInteger(after)||after<0))throw new Fault(400,'网络通知游标无效');
 const latest=b.s.get("SELECT COALESCE(MAX(rowid),0) AS n FROM records WHERE kind='notice' AND owner=? AND json_extract(data,'$.kind')='network_quota'",owner).n;
 const reset=after!==null&&after>latest;
 const rows=after===null||reset?[]:b.s.all("SELECT rowid AS sequence,id FROM records WHERE kind='notice' AND owner=? AND json_extract(data,'$.kind')='network_quota' AND rowid>? ORDER BY rowid LIMIT 100",owner,after);
 return {latestSequence:latest,nextSequence:after===null||reset?latest:rows.at(-1)?.sequence??after,reset,items:rows.map(r=>({...r,kind:'network_quota'}))};
}
