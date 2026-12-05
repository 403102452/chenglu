import {randomUUID} from 'node:crypto';
import {hash} from './store.mjs';
import {Fault} from './service.mjs';
const need=(v,m,status=400)=>{if(!v)throw new Fault(status,m)};
const text=(v,n,max=100)=>{need(typeof v==='string'&&v.trim()&&v.length<=max,n+'不正确');return v.trim()};
const canonical=v=>Array.isArray(v)?v.map(canonical):v&&typeof v==='object'?Object.fromEntries(Object.keys(v).sort().map(k=>[k,canonical(v[k])])):v;
export class ManagedExits {
  constructor(business){this.b=business;this.s=business.s}
  slots(license){const terms=this.s.recordByID('license-terms',license.id+':terms')?.data||{};return terms.managedExitSlots??(terms.account?1:0)}
  stock(id){const r=this.s.recordByID('exit-stock',text(id,'库存编号'));need(r,'出口库存不存在',404);return r}
  safe(r){const {secret,fingerprints,...data}=r.data;return {id:r.id,...data,updated:r.updated,testOnly:true,upstreamProvisioned:!!data.ingressJobId}}
  list(admin){this.b.admin(admin);for(const uid of new Set(this.s.records('exit-assignment').filter(r=>r.data.active).map(r=>r.owner))){this.b.reconcileRenewals(uid);this.sweep(uid)}return this.s.records('exit-stock').map(r=>this.safe(r))}
  save(admin,input){
    this.b.admin(admin);need(input.testOnly===true,'仅支持本机测试出口库存');
    const name=text(input.name,'出口名称'),expectedIPv4=text(input.expectedIPv4,'预期出口IPv4',15);
    need(/^(?:\d{1,3}\.){3}\d{1,3}$/.test(expectedIPv4)&&expectedIPv4.split('.').every(x=>+x<=255),'预期出口必须为IPv4');
    need(input.provider&&Object.keys(input.provider).length===1&&Array.isArray(input.provider.proxies)&&input.provider.proxies.length>0&&input.provider.proxies.length<=32,'库存配置只接受1–32条proxies线路');
    need(JSON.stringify(input.provider).length<=500000,'配置过大');
    const names=new Set(),fingerprints=[];
    for(const p of input.provider.proxies){
      need(p&&typeof p==='object'&&!Array.isArray(p),'线路格式不正确');const name=text(p.name,'线路名称');need(!names.has(name),'线路名称不能重复');names.add(name);
      need(['ss','vmess','vless','trojan','hysteria2','socks5','http'].includes(p.type),'线路协议不支持');
      const credentialFields=['socks5','http'].includes(p.type)?['username','password']:['vmess','vless'].includes(p.type)?['uuid']:['password'];
      need(credentialFields.every(k=>typeof p[k]==='string'&&p[k].trim().length>0&&p[k].length<=4096),'自营库存需要完整的逐用户接入凭据');
      need(!['username','password','uuid','auth','private-key','token'].some(k=>k in p&&!credentialFields.includes(k)),'线路包含不适用于此协议的凭据字段');
      need(typeof p.server==='string'&&p.server.length>0&&p.server.length<=253&&!/[\s/:]/.test(p.server),'线路服务器需为IPv4或域名');need(Number.isInteger(p.port)&&p.port>0&&p.port<=65535,'线路端口不正确');
      need(!['dialer-proxy','interface-name','routing-mark','ip-version'].some(k=>k in p),'库存线路不能指定外部代理或路由');
      // Display names, UDP flags and transport tuning must not disguise a reused credential.
      const connection=Object.fromEntries(['type','server','port','username','password','uuid','auth','private-key','token'].filter(k=>k in p).map(k=>[k,k==='server'?p[k].toLowerCase():p[k]]));
      fingerprints.push(hash(JSON.stringify(canonical(connection))));
    }
    need(new Set(fingerprints).size===fingerprints.length,'不能用不同名称重复同一条线路');
    const id=input.id?text(input.id,'库存编号'):randomUUID();
    return this.s.transaction(()=>{
      const old=input.id?this.stock(id):null;need(!old||old.data.state!=='assigned','已分配出口须先撤销，再更换线路',409);
      need(!old?.data.ingressJobId,'执行器管理的库存不可手动轮换，请新建开通任务',409);
      if(old)need(input.generation===old.data.generation,'库存已更新，请刷新后重试',409);
      // Separate credentials may share a fixed exit IP. Delivered credential fingerprints remain globally quarantined.
      if(!old)need(this.s.records('exit-stock').length<100,'本机库存上限100个',409);
      for(const f of fingerprints)need(!this.s.recordByID('exit-delivered-route','route-'+f),'此线路曾经交付，不能重新分配；请先在上游轮换凭据并提供全新线路配置',409);
      if(old?.data.state==='quarantine')need(input.confirmRotated===true,'请确认已在上游撤销旧凭据并轮换所有线路');
      const data={name,expectedIPv4,secret:this.s.encrypt(input.provider),fingerprints,routeCount:names.size,state:'available',assignmentId:null,licenseId:null,userId:null,generation:(old?.data.generation||0)+1,testOnly:true};
      this.s.record('exit-stock',id,null,data);this.s.audit(admin.id,'exit.stock.save',id,{generation:data.generation,routeCount:data.routeCount});return this.safe(this.stock(id));
    });
  }
  assign(admin,input){
    this.b.admin(admin);const stockId=text(input.stockId,'库存编号'),licenseId=text(input.licenseId,'授权编号');
    const license=this.s.get('SELECT * FROM licenses WHERE id=?',licenseId);need(license,'授权不存在',404);this.b.reconcileRenewals(license.user_id);this.sweep(license.user_id);
    return this.s.transaction(()=>{
      const stock=this.stock(stockId),user=this.s.get('SELECT * FROM users WHERE id=?',license.user_id);
      need(input.generation===stock.data.generation,'库存已更新，请刷新后重试',409);
      need(this.b.licenseActive(license)&&user&&!user.disabled,'授权或用户不可用',409);
      if(stock.data.state==='assigned'&&stock.data.licenseId===licenseId)return this.safe(stock);
      need(stock.data.state==='available','出口已分配或在隔离中',409);
      for(const f of stock.data.fingerprints)need(!this.s.recordByID('exit-delivered-route','route-'+f),'库存线路已由另一份记录交付，请轮换配置',409);
      need(this.s.records('exit-assignment',license.user_id).filter(r=>r.data.active&&r.data.licenseId===licenseId).length<this.slots(license),'此授权的专属出口名额不足',409);
      need(this.s.records('exit',license.user_id).filter(r=>r.data.active).length<5,'用户已有5个有效出口，请先移除一个',409);
      const assignmentId=randomUUID(),exitId=randomUUID(),now=this.b.now();
      this.s.record('exit-assignment',assignmentId,license.user_id,{stockId,licenseId,exitId,active:true,assignedAt:now});
      this.s.record('exit',exitId,license.user_id,{name:stock.data.name,expectedIPv4:stock.data.expectedIPv4,secret:stock.data.secret,active:true,testOnly:true,source:'managed',licenseId,stockId,assignmentId});
      for(const f of stock.data.fingerprints)this.s.record('exit-delivered-route','route-'+f,null,{stockId,assignmentId,deliveredAt:now});
      this.s.record('exit-stock',stockId,null,{...stock.data,state:'assigned',assignmentId,licenseId,userId:license.user_id});
      this.s.bump();this.s.audit(admin.id,'exit.assign',stockId,{assignmentId,licenseId,exitId});this.b.notice(license.user_id,'测试专属出口已分配','可在我的出口查看，并在客户端同步签名配置。测试分配不证明上游IP独享。');return this.safe(this.stock(stockId));
    });
  }
  revokeInternal(assignment,actor,reason){
    if(!assignment.data.active)return;
    const a=assignment.data,stock=this.stock(a.stockId),exit=this.s.recordByID('exit',a.exitId);
    if(exit)this.s.record('exit',exit.id,exit.owner,{...exit.data,active:false});
    this.s.record('exit-assignment',assignment.id,assignment.owner,{...a,active:false,revokedAt:this.b.now(),reason});
    if(stock.data.assignmentId===assignment.id)this.s.record('exit-stock',stock.id,null,{...stock.data,state:'quarantine',assignmentId:null,licenseId:null,userId:null});
    this.s.bump();this.s.audit(actor,'exit.revoke',stock.id,{assignmentId:assignment.id,reason});this.b.notice(assignment.owner,'测试出口已撤销',reason+(a.ingressJobId?'。已排队请求接入执行器停用；以回执为准，失联时旧租期到期停止新连接，已有连接按条款处理。':'。客户端下次同步后移除此出口；离线签名配置最长15分钟失效。上游凭据需管理员另行撤销。'));
  }
  revoke(admin,input){this.b.admin(admin);const reason=text(input.reason,'撤销原因',1000);return this.s.transaction(()=>{const stock=this.stock(input.stockId),assignment=this.s.recordByID('exit-assignment',text(input.assignmentId,'分配编号'));need(assignment&&assignment.data.stockId===stock.id,'分配记录不一致',409);if(!assignment.data.active)return {...this.safe(stock),originalAlreadyRevoked:true};need(stock.data.state==='assigned'&&stock.data.assignmentId===assignment.id,'分配已变化，请刷新',409);this.revokeInternal(assignment,admin.id,reason);return this.safe(this.stock(stock.id))})}
  revokeLicense(licenseId,actor,reason){for(const r of this.s.records('exit-assignment'))if(r.data.active&&r.data.licenseId===licenseId)this.revokeInternal(r,actor,reason)}
  sweep(uid){return this.s.transaction(()=>{const user=this.s.get('SELECT * FROM users WHERE id=?',uid);for(const r of this.s.records('exit-assignment',uid))if(r.data.active&&(!user||user.disabled||!this.b.licenseActive(this.s.get('SELECT * FROM licenses WHERE id=?',r.data.licenseId))))this.revokeInternal(r,null,'用户或授权已失效')})}
  renew(uid,previous,next,terms){
    let available=(terms.managedExitSlots??(terms.account?1:0))-this.s.records('exit-assignment',uid).filter(r=>r.data.active&&r.data.licenseId===next.id).length,changed=false;
    for(const r of this.s.records('exit-assignment',uid).filter(r=>r.data.active&&r.data.licenseId===previous.id)){
      if(available--<=0)break;
      const stock=this.stock(r.data.stockId),exit=this.s.recordByID('exit',r.data.exitId);if(!exit||stock.data.assignmentId!==r.id)continue;
      this.s.record('exit-assignment',r.id,uid,{...r.data,licenseId:next.id});this.s.record('exit',exit.id,uid,{...exit.data,licenseId:next.id});this.s.record('exit-stock',stock.id,null,{...stock.data,licenseId:next.id});this.s.audit(uid,'exit.renew',stock.id,{from:previous.id,to:next.id});changed=true;
    }return changed;
  }
}
