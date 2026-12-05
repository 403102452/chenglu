import {recordQuotaNotice} from './network-notices.mjs';
import {networkDiagnostics} from './network-diagnostics.mjs';
import {randomUUID,randomBytes} from 'node:crypto';
import {isAbsolute} from 'node:path';
import {isIP} from 'node:net';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';
import {networkPolicy} from './managed-network.mjs';
import {ingressControl,remoteControlConfiguration} from './ingress-client.mjs';
const need=(v,m,status=400)=>{if(!v)throw new Fault(status,m)};
const LEASE=90000,RENEW=60000;
const same=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
function configuration(input){
  need(input&&typeof input==='object','接入执行器配置无效');
  const {directory,server,port,tls=false,sni=null,expectedIPv4}=input;
  need(!(input.control&&directory),'不能同时指定远程控制和本机目录');
  const control=input.control?remoteControlConfiguration(input.control):null;
  if(!control)need(typeof directory==='string'&&isAbsolute(directory),'执行器目录需为绝对路径');
  need(typeof server==='string'&&server.length<=253&&/^[a-zA-Z0-9.-]+$/.test(server),'入口需为IPv4或域名');
  need(Number.isInteger(port)&&port>0&&port<=65535&&typeof tls==='boolean','入口端口或TLS配置无效');
  need(tls||server==='127.0.0.1','非回环入口必须启用TLS');
  need(sni===null||(tls&&typeof sni==='string'&&sni.length<=253&&/^[a-zA-Z0-9.-]+$/.test(sni)),'TLS服务器名称无效');
  need(isIP(expectedIPv4)===4,'需配置预期固定IPv4出口');
  let entries;
  if(input.entries!==undefined){
    const host=v=>typeof v==='string'&&v.length<=253&&v.split('.').every(p=>/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(p));
    need(Array.isArray(input.entries)&&input.entries.length>=1&&input.entries.length<=4,'备用入口需为1到4个');
    need(tls&&host(sni)&&!isIP(sni)&&host(server),'多入口必须启用TLS并指定共同证书域名');
    const seen=new Set([server.toLowerCase()+':'+port]);
    entries=input.entries.map(e=>{
      need(e&&typeof e==='object'&&!Array.isArray(e)&&Object.keys(e).sort().join(',')==='port,server'&&host(e.server)&&Number.isInteger(e.port)&&e.port>=1&&e.port<=65535,'备用入口仅允许有效的server和port');
      const key=e.server.toLowerCase()+':'+e.port;need(!seen.has(key),'入口不能重复');seen.add(key);
      return {server:e.server,port:e.port};
    });
  }
  return {...(control?{control}:{directory}),server,port,tls,sni,expectedIPv4,...(entries?{entries}:{})};
}
export class IngressProvisioning {
  constructor(business,options=null,{control=ingressControl}={}){
    this.b=business;this.s=business.s;this.options=options?configuration(options):null;this.fingerprint=this.options?hash(JSON.stringify(this.options)):null;this.control=control;this.closed=false;this.running=null;
    this.inflight=new Map();this.retryAfter=0;this.rerun=false;
  }
  get(id){return this.s.recordByID('ingress-job',id)}
  patch(id,data){const r=this.get(id);this.s.record('ingress-job',id,r.owner,{...r.data,...data});return this.get(id)}
  safe(r){const d=r.data;return {id:r.id,userId:r.owner,licenseId:d.licenseId,name:d.name,state:((d.state==='active'||d.state==='quota-exhausted')&&(!d.checkedAt||this.b.now()-d.checkedAt>=15000))?'unknown':d.state,desiredActive:!d.cancelled,assignmentId:d.assignmentId??null,stockId:d.stockId??null,checkedAt:d.checkedAt??null,error:d.error??null,leaseExpiresAt:d.receipt?.expires??null,connections:d.receipt&&this.b.now()-d.checkedAt<15000?d.receipt.connections:null,testOnly:true}}
  list(admin){this.b.admin(admin);return {configured:!!this.options,transport:this.options?.control?'pinned-mutual-tls':'local-owner-unix-socket',leaseSeconds:90,graceAfterLease:true,remoteDeploymentVerified:false,jobs:this.s.records('ingress-job').map(r=>this.safe(r))}}
  terms(license){return networkPolicy(this.s.recordByID('license-terms',license.id+':terms')?.data.managedNetworkPolicy)}
  policy(license){const p=this.terms(license);need(p.overage!=='unspecified'&&p.existingConnections!=='unspecified','购买时的套餐尚未约定超限和存量连接策略',409);const {video,downloads,...result}=p;return result}
  async provision(admin,input,{wait=true}={}){
    this.b.admin(admin);need(this.options,'尚未配置本机接入执行器',409);
    need(typeof input.requestKey==='string'&&input.requestKey.length>=8&&input.requestKey.length<=128,'请提供开通请求编号');
    need(typeof input.name==='string'&&input.name.trim().length>0&&input.name.length<=100,'出口名称不正确');
    const name=input.name.trim(),id='ingress-'+hash(input.requestKey),request=hash(JSON.stringify({licenseId:input.licenseId,name,fingerprint:this.fingerprint,confirmUnspecifiedLimits:input.confirmUnspecifiedLimits===true}));
    let r=this.get(id);
    if(r){need(r.data.request===request,'同一请求编号不能用于不同开通内容',409)}
    else {
      const l=this.s.get('SELECT * FROM licenses WHERE id=?',input.licenseId);need(l,'授权不存在',404);
      this.b.reconcileRenewals(l.user_id);this.b.managedExits.sweep(l.user_id);
      const user=this.s.get('SELECT * FROM users WHERE id=?',l.user_id);need(this.b.licenseActive(l)&&user&&!user.disabled,'用户或授权不可用',409);
      const policy=this.policy(l);need(input.confirmUnspecifiedLimits===true||['monthlyBytes','rateMbps','connections'].every(k=>policy[k]!==null),'留空额度在执行器中不设上限，需要明确确认',409);
      const pending=this.s.records('ingress-job',l.user_id).filter(r=>!r.data.assignmentId&&!r.data.cancelled);
      need(this.s.records('ingress-job').length<100,'本机开通任务已达100条',409);
      need(this.s.records('exit-assignment',l.user_id).filter(r=>r.data.active&&r.data.licenseId===l.id).length+pending.filter(r=>r.data.licenseId===l.id).length<this.b.managedExits.slots(l),'此授权的自营出口名额不足',409);
      need(this.s.records('exit',l.user_id).filter(r=>r.data.active).length+pending.length<5,'有效或待开通出口已达5个',409);
      this.s.record('ingress-job',id,l.user_id,{name,request,transport:this.options.control?'pinned-mutual-tls':'local-owner-unix-socket',licenseId:l.id,adminId:admin.id,fingerprint:this.fingerprint,username:'cl_'+randomUUID().replaceAll('-',''),binding:'cl_'+hash(this.s.keys.instanceId+id+this.fingerprint),secret:this.s.encrypt({password:randomBytes(32).toString('base64url')}),state:'pending',cancelled:false,grantTrackingVersion:1,grantAttemptedAt:null,remoteEpoch:null,remoteRevision:null,createdAt:this.b.now()});
      this.s.audit(admin.id,'ingress.provision.request',id,{licenseId:l.id});
    }
    if(wait)await this.reconcile();else this.schedule();return this.safe(this.get(id));
  }
  async cancel(admin,input,{wait=true}={}){this.b.admin(admin);const r=this.get(input.id);need(r,'开通任务不存在',404);this.s.transaction(()=>{this.patch(r.id,{cancelled:true,state:'revoke-pending'});const a=r.data.assignmentId&&this.s.recordByID('exit-assignment',r.data.assignmentId);if(a?.data.active)this.b.managedExits.revokeInternal(a,admin.id,'接入服务停用');this.s.audit(admin.id,'ingress.cancel',r.id)});if(wait)await this.reconcile();else this.schedule();return this.safe(this.get(r.id))}
  desired(id){
    let r=this.get(id);this.b.reconcileRenewals(r.owner);this.b.managedExits.sweep(r.owner);
    const a=r.data.assignmentId&&this.s.recordByID('exit-assignment',r.data.assignmentId);
    if(a&&a.data.licenseId!==r.data.licenseId)r=this.patch(id,{licenseId:a.data.licenseId});
    const l=this.s.get('SELECT * FROM licenses WHERE id=?',r.data.licenseId),u=this.s.get('SELECT * FROM users WHERE id=?',r.owner);
    return {r,l,active:!r.data.cancelled&&!!u&&!u.disabled&&this.b.licenseActive(l)&&(!r.data.assignmentId||!!a?.data.active)};
  }
  validate(r,v){
    need(v&&v.username===r.data.username&&v.binding===r.data.binding&&v.source==='ingress-authoritative'&&v.listener===true,'执行器身份或绑定不匹配',409);
    need(Number.isSafeInteger(v.revision)&&v.revision>=1&&Number.isSafeInteger(v.epoch)&&v.epoch>=1&&typeof v.enabled==='boolean'&&typeof v.effective==='boolean'&&(v.expires===null||Number.isSafeInteger(v.expires))&&Number.isSafeInteger(v.connections)&&v.connections>=0&&v.usage&&['uploadBytes','downloadBytes'].every(k=>Number.isSafeInteger(v.usage[k])&&v.usage[k]>=0),'执行器回执格式无效',409);
    need(Number.isSafeInteger(v.measuredAt)&&Math.abs(this.b.now()-v.measuredAt)<10000,'执行器时间不一致',409);
    need(!r.data.remoteRevision||v.revision>=r.data.remoteRevision,'执行器状态版本回退',409);
    need(['active','quota-exhausted','disabled-or-expired'].includes(v.accessState)&&typeof v.usage.period==='string'&&/^\d{4}-(0[1-9]|1[0-2])$/.test(v.usage.period),'计量周期或接入状态无效',409);
    const {video,downloads,...policy}=networkPolicy(v.policy);
    need(policy.overage!=='unspecified'&&policy.existingConnections!=='unspecified','执行条款缺失',409);
    const projected=Object.fromEntries(['username','binding','revision','epoch','enabled','effective','expires','connections','measuredAt','source','listener','accessState'].map(k=>[k,v[k]]));
    projected.policy=policy;projected.usage=Object.fromEntries(['period','uploadBytes','downloadBytes'].map(k=>[k,v.usage[k]]));
    projected.diagnostics=networkDiagnostics(v.diagnostics,this.b.now());
    return projected;
  }
  async rpc(id,input){const v=await this.control(this.options.control??this.options.directory,input);if(this.closed)return null;return this.validate(this.get(id),v)}
  receipt(id,v,state){this.patch(id,{receipt:v,checkedAt:this.b.now(),remoteRevision:v.revision,remoteEpoch:v.epoch,state,error:null})}
  async disable(id,v){
    this.patch(id,{cancelled:true,state:'revoke-pending'});
    const job=this.get(id).data;
    if(!v&&!job.assignmentId&&job.grantTrackingVersion===1&&Number.isSafeInteger(job.grantAttemptedAt)&&job.remoteRevision===null){
      // The first grant may have been lost before reaching the server. For an
      // undelivered credential only, create a DISABLED record with compare/create
      // revision 0, so settlement can obtain an actual zero-connection receipt.
      // Previously allocated or observed credentials are never recreated here.
      const license=this.s.get('SELECT * FROM licenses WHERE id=?',job.licenseId);
      v=await this.rpc(id,{action:'put-user',user:{username:job.username,binding:job.binding,password:this.s.decrypt(job.secret).password,enabled:false,expires:this.b.now(),policy:this.policy(license),expectedRevision:0}});if(this.closed)return;
    }
    if(v?.enabled){v=await this.rpc(id,{action:'disable',username:this.get(id).data.username});if(this.closed)return}
    if(v){need(!v.enabled,'执行器未确认停用',409);this.receipt(id,v,v.connections===0?'stopped':'draining')}
    else{
      const d=this.get(id).data,neverGranted=d.grantTrackingVersion===1&&d.grantAttemptedAt===null&&!d.assignmentId;
      this.patch(id,{state:neverGranted?'stopped':'review-required',receipt:null,absenceVerifiedAt:neverGranted?this.b.now():null,checkedAt:this.b.now(),error:neverGranted?null:'执行器用户缺失且无法排除历史开通，需核对原凭据和存量连接'});
    }
  }
  allocate(id){
    const {r,l,active}=this.desired(id);need(active,'开通期间授权已撤销',409);if(r.data.assignmentId)return;
    this.s.transaction(()=>{
      const admin=this.s.get('SELECT * FROM users WHERE id=?',r.data.adminId),o=this.options;
      const password=this.s.decrypt(r.data.secret).password;
      const provider={proxies:[{server:o.server,port:o.port},...(o.entries??[])].map((entry,i)=>({name:i===0?'固定出口入口':`固定出口备用入口 ${i}`,type:'http',...entry,username:r.data.username,password,tls:o.tls,...(o.sni?{sni:o.sni}:{}),'skip-cert-verify':false}))};
      const stock=this.b.managedExits.save(admin,{name:r.data.name,expectedIPv4:o.expectedIPv4,provider,testOnly:true});
      const result=this.b.managedExits.assign(admin,{stockId:stock.id,generation:stock.generation,licenseId:l.id});
      for(const [kind,rid] of [['exit-stock',result.id],['exit-assignment',result.assignmentId]]){const record=this.s.recordByID(kind,rid);this.s.record(kind,rid,record.owner,{...record.data,ingressJobId:id})}
      const a=this.s.recordByID('exit-assignment',result.assignmentId),exit=this.s.recordByID('exit',a.data.exitId);this.s.record('exit',exit.id,exit.owner,{...exit.data,ingressJobId:id});
      this.patch(id,{stockId:result.id,assignmentId:result.assignmentId,exitId:exit.id});
    });
  }
  async sync(id){
    if(this.closed)return;
    if(this.inflight.has(id))return this.inflight.get(id);
    const task=this.syncJob(id).finally(()=>this.inflight.delete(id));this.inflight.set(id,task);return task;
  }
  async syncJob(id){
    let {r,l,active}=this.desired(id);if(r.data.fingerprint!==this.fingerprint){this.patch(id,{state:'review-required',receipt:null,checkedAt:null,error:'执行器配置已变化；原租期到期后停止，不迁移凭据'});return}
    let v;
    try{v=await this.rpc(id,{action:'status',username:r.data.username})}catch(e){if(e.status!==404)throw e;v=null}
    if(this.closed)return;
    ({r,l,active}=this.desired(id));
    if(!active){await this.disable(id,v);return}
    if((!v&&r.data.assignmentId)||(v&&(!v.enabled||(r.data.remoteEpoch!==null&&v.epoch!==r.data.remoteEpoch)))){
      this.patch(id,{cancelled:true,state:'review-required',error:'执行器凭据被删除、停用或轮换；不会自动恢复'});
      const a=r.data.assignmentId&&this.s.recordByID('exit-assignment',r.data.assignmentId);if(a?.data.active)this.b.managedExits.revokeInternal(a,null,'执行器凭据发生变化');
      // A matching binding with rotated credentials still belongs to this job.
      await this.disable(id,v);return;
    }
    const policy=this.policy(l),expires=Math.min(l.expires??Infinity,this.b.now()+LEASE);
    if(!v||v.expires===null||v.expires<this.b.now()+RENEW||v.expires>expires||!same(policy,v.policy)){
      // Persist before the RPC. A lost response must never be confused with a
      // credential that was provably never submitted to the executor.
      this.patch(id,{grantAttemptedAt:r.data.grantAttemptedAt??this.b.now(),absenceVerifiedAt:null});
      v=await this.rpc(id,{action:'put-user',user:{username:r.data.username,binding:r.data.binding,enabled:true,expires,policy,expectedRevision:v?.revision??0,...(!v?{password:this.s.decrypt(r.data.secret).password}:{})}});
      if(this.closed)return;
      need(v.enabled&&v.effective&&v.expires===expires&&same(v.policy,policy),'执行器未确认开通条款',409);
    }
    // Revocation during IPC always wins over an older grant request.
    if(!this.desired(id).active){await this.disable(id,v);return}
    try{this.allocate(id)}catch{await this.disable(id,v);throw new Fault(409,'业务分配失败，已发起回收执行器权限')}
    this.receipt(id,v,v.accessState==='quota-exhausted'?'quota-exhausted':'active');
    try{recordQuotaNotice(this.b,this.get(id),v)}catch{/* Retry on the next fresh receipt; never disrupt an access lease for an inbox write failure. */}
  }
  priority(id){
    try{const {r,active}=this.desired(id);return [active?1:0,r.data.receipt?.expires??Infinity,r.data.createdAt,id]}
    catch{return [0,0,0,id]}
  }
  reconcile(){
    if(this.closed||!this.options)return Promise.resolve();if(this.running)return this.running;
    const pending=new Set(this.s.records('ingress-job').map(r=>r.id));let unavailable=false;
    const next=()=>{
      // Re-evaluate intent between completions: a newly revoked user moves ahead
      // of renewals. Each ID is dispatched once in a cycle, never concurrently.
      const ranked=[...pending].map(id=>({id,key:this.priority(id)}));
      ranked.sort((a,b)=>{for(let i=0;i<4;i++){if(a.key[i]<b.key[i])return -1;if(a.key[i]>b.key[i])return 1}return 0});
      const id=ranked[0]?.id;if(id)pending.delete(id);return id;
    };
    const worker=async()=>{while(!this.closed&&!unavailable){const id=next();if(!id)return;try{await this.sync(id);if(!this.closed)this.b.commerce.settleReadyRefunds()}catch(error){
      if(!(error instanceof Fault)&&(!error.status||[401,403,429].includes(error.status)||error.status>=500)){unavailable=true;this.retryAfter=Date.now()+5000}
      if(!this.closed){const current=this.get(id);this.patch(id,{state:current.data.cancelled?'revoke-pending':'pending',error:'执行器未确认；自动重试，旧租期到期后停止',receipt:null,checkedAt:null})}
    }}};
    this.running=Promise.all(Array.from({length:Math.min(6,pending.size)},worker)).finally(()=>{this.running=null;if(this.rerun){this.rerun=false;this.schedule()}});return this.running;
  }
  schedule(){
    if(this.closed||!this.options)return;
    if(this.running){this.rerun=true;return}
    if(this.wake)return;
    this.wake=setTimeout(()=>{this.wake=null;this.reconcile().catch(()=>{/* never log transport payloads */})},Math.max(0,this.retryAfter-Date.now()));this.wake.unref();
  }
  start(){if(this.options&&!this.timer){this.schedule();this.timer=setInterval(()=>this.schedule(),5000);this.timer.unref()}}
  async stop(){this.closed=true;clearInterval(this.timer);clearTimeout(this.wake);await Promise.allSettled([this.running,...this.inflight.values()])}
}
