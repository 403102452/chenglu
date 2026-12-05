import {networkDiagnostics} from './network-diagnostics.mjs';
import {Fault} from './service.mjs';

// Commercial terms describe a future authoritative ingress policy. They do not
// imply that the local business service can enforce a remote proxy's limits.
export function networkPolicy(input={}) {
  if(!input||typeof input!=='object'||Array.isArray(input))throw new Fault(400,'自营网络条款格式不正确');
  const allowed=['monthlyBytes','rateMbps','connections','video','downloads','overage','existingConnections','graceSeconds'];
  if(Object.keys(input).some(k=>!allowed.includes(k)))throw new Fault(400,'自营网络条款包含未知字段');
  const number=(k,max)=>{const v=input[k]??null;if(v!==null&&(!Number.isSafeInteger(v)||v<1||v>max))throw new Fault(400,k+'需为正整数或留空');return v};
  const choice=(k,options,fallback)=>{const v=input[k]??fallback;if(!options.includes(v))throw new Fault(400,k+'不正确');return v};
  const policy={monthlyBytes:number('monthlyBytes',Number.MAX_SAFE_INTEGER),rateMbps:number('rateMbps',1000000),connections:number('connections',1000000),video:choice('video',['unspecified','allowed','excluded'],'unspecified'),downloads:choice('downloads',['unspecified','allowed','excluded'],'unspecified'),overage:choice('overage',['unspecified','suspend','notify'],'unspecified'),existingConnections:choice('existingConnections',['unspecified','disconnect','grace'],'unspecified'),graceSeconds:number('graceSeconds',86400)};
  if(policy.existingConnections==='grace'&&policy.graceSeconds===null)throw new Fault(400,'宽限策略需要明确秒数');
  if(policy.existingConnections!=='grace'&&policy.graceSeconds!==null)throw new Fault(400,'仅宽限策略可设置宽限秒数');
  return policy;
}

export function managedNetworkStatus(business,exit) {
  const data=exit.data;
  if(data.source!=='managed')return null;
  const terms=business.s.recordByID('license-terms',data.licenseId+':terms')?.data;
  const policy=networkPolicy(terms?.managedNetworkPolicy);
  const result={
    schema:1,assignmentId:data.assignmentId,licenseId:data.licenseId,
    entitlement:data.active?'active':'revoked',policy,
    authority:{state:'not-connected',enforced:false,credentialRevocation:data.active?'unverified':'pending-upstream',existingConnections:'unknown'},
    usage:{source:'upstream',state:'unknown',uploadBytes:null,downloadBytes:null,connections:null,measuredAt:null},
    diagnostics:['client-entry','entry-exit','exit-target'].map(stage=>({stage,state:'unknown',measuredAt:null})),
    exitPolicy:{expectedIPv4:data.expectedIPv4,crossExitFailover:false,sharedIPv4Allowed:true},
  };
  if(data.ingressJobId){
    const job=business.s.recordByID('ingress-job',data.ingressJobId)?.data,v=job?.receipt;
    const fresh=v&&job.checkedAt<=business.now()&&business.now()-job.checkedAt<15000&&v.binding===job.binding;
    result.authority={state:fresh?job.state:'unknown',enforced:!!fresh,credentialRevocation:data.active?(fresh&&v.enabled?'active':'unknown'):(fresh&&!v.enabled?'confirmed':'pending-upstream'),existingConnections:fresh?(v.connections===0?'none':!v.enabled?'draining':'active'):'unknown',leaseExpiresAt:fresh?v.expires:null,measurementScope:'TCP admitted payload bytes; UTC month; no UDP',publicExitVerified:false};
    if(fresh){
      result.usage={source:'ingress-authoritative',state:'measured',period:v.usage.period,uploadBytes:v.usage.uploadBytes,downloadBytes:v.usage.downloadBytes,connections:v.connections,measuredAt:job.checkedAt};
      const diagnostics=networkDiagnostics(v.diagnostics,business.now());
      result.diagnostics=[['client-entry','clientEntry'],['entry-exit','entryExit'],['exit-target','exitTarget']].map(([stage,key])=>({stage,...diagnostics[key]}));
    }
  }
  return result;
}
// Stale authority removes only this managed exit from newly issued configs.
export function managedExitDeliverable(business,exit){
  if(!exit.data.ingressJobId)return true;
  const network=managedNetworkStatus(business,exit),job=business.s.recordByID('ingress-job',exit.data.ingressJobId)?.data;
  return !!(network.authority.enforced&&job.receipt?.effective&&job.receipt.expires>business.now()&&!job.cancelled&&job.receipt.accessState==='active');
}
