import {networkDiagnostics} from './network-diagnostics.mjs';
import {Fault} from './service.mjs';
import {managedNetworkStatus} from './managed-network.mjs';

// Display-only signed feed, including inactive managed assignments. Never adds
// routes to config(), performs provisioning or counts client bytes as metering.
export function deviceNetworkStatus(b,secret,input){
 const {device:d,license:l}=b.deviceAuth(secret);
 if(!input||typeof input.nonce!=='string'||!/^[-0-9a-f]{36}$/i.test(input.nonce)||!/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(input.nonce))throw new Fault(400,'网络状态请求编号无效');
 b.managedExits.sweep(d.user_id);
 const now=b.now(),items=b.s.records('exit',d.user_id).filter(r=>r.data.source==='managed'&&r.data.licenseId===l.id).slice(-50).map(r=>{
  const n=managedNetworkStatus(b,r),fresh=n.usage.state==='measured',job=r.data.ingressJobId&&b.s.recordByID('ingress-job',r.data.ingressJobId)?.data;
  const states=['active','quota-exhausted','pending','revoke-pending','draining','stopped','review-required','unknown'];
  const state=states.includes(n.authority.state)?n.authority.state:'not-connected';
  return {id:r.id,name:r.data.name,expectedIPv4:r.data.expectedIPv4??null,testOnly:!!r.data.testOnly,
   diagnostics:networkDiagnostics(fresh?job?.receipt?.diagnostics:null,now),
   entitlement:r.data.active?'active':'revoked',state,policy:n.policy,
   authority:r.data.ingressJobId?(job?.transport??'local-owner-unix-socket'):'not-connected',checkedAt:fresh?n.usage.measuredAt:null,
   usage:fresh?{period:n.usage.period,uploadBytes:n.usage.uploadBytes,downloadBytes:n.usage.downloadBytes}:null,
   connections:fresh?n.usage.connections:null,enabled:fresh?job.receipt.enabled:null,leaseExpiresAt:fresh?job.receipt.expires:null};
 });
 return b.s.signed({schema:1,topic:'device-network',mode:b.mode,deviceId:d.id,licenseId:l.id,nonce:input.nonce,issuedAt:now,expiresAt:now+30000,items});
}
