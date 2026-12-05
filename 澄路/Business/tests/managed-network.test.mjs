import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import vm from 'node:vm';
import {Store} from '../src/store.mjs';
import {Business} from '../src/service.mjs';
import {networkPolicy} from '../src/managed-network.mjs';

const password='Managed-network-fixture-42';
function fixture(t){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-managed-network-')),s=new Store(folder),b=new Business(s);
 t.after(()=>{s.close();rmSync(folder,{recursive:true,force:true})});
 const admin=s.get("SELECT * FROM users WHERE role='admin'");
 function customer(email){const u=b.createUser({email,password});b.accept(u,{version:b.agreement,accepted:true});const o=b.createOrder(u,{planId:'bundle',requestKey:'fixture'});b.sandboxPay(u,{orderId:o.id,confirmTest:true});const l=s.get('SELECT * FROM licenses WHERE order_id=?',o.id);const d=b.activate(u,{code:b.revealCode(u,l.id).code,installation:email,name:'Fixture',platform:'macos'});return {u,l,d}}
 const stock=secret=>b.managedExits.save(admin,{name:'Shared fixed exit',expectedIPv4:'203.0.113.7',testOnly:true,provider:{proxies:[{name:'entry',type:'socks5',server:'127.0.0.1',port:31000,username:secret,password:'synthetic-'+secret}]}});
 const assign=(x,who)=>b.managedExits.assign(admin,{stockId:x.id,generation:x.generation,licenseId:who.l.id});
 const config=who=>JSON.parse(Buffer.from(b.config(who.d.deviceToken).payload,'base64'));
 return {s,b,admin,customer,stock,assign,config};
}
test('unconfigured network policy never invents quotas, prohibited uses or upstream measurements',t=>{
 const x=fixture(t),a=x.customer('one@example.test');x.assign(x.stock('one'),a);
 const network=x.b.listExits(a.u)[0].network;
 assert.equal(network.policy.monthlyBytes,null);assert.equal(network.policy.video,'unspecified');assert.equal(network.policy.downloads,'unspecified');
 assert.equal(network.authority.enforced,false);assert.equal(network.authority.state,'not-connected');assert.equal(network.usage.uploadBytes,null);assert.equal(network.usage.downloadBytes,null);assert.equal(network.usage.connections,null);assert.equal(network.usage.measuredAt,null);
 assert.deepEqual(network.diagnostics.map(d=>[d.stage,d.state]),[['client-entry','unknown'],['entry-exit','unknown'],['exit-target','unknown']]);
});
test('two users share one IPv4 with distinct credentials; revoking one preserves other user and BYO',t=>{
 const x=fixture(t),a=x.customer('one@example.test'),b=x.customer('two@example.test');
 const first=x.assign(x.stock('one'),a),second=x.assign(x.stock('two'),b);
 const self=x.b.saveExit(a.u,{name:'BYO',provider:{proxies:[{name:'self',type:'socks5',server:'127.0.0.1',port:31001}]}});
 const before=x.config(b);assert.equal(before.exits[0].expectedIPv4,'203.0.113.7');
 x.b.managedExits.revoke(x.admin,{stockId:first.id,assignmentId:first.assignmentId,reason:'test only'});
 assert.deepEqual(x.config(a).exits.map(e=>e.id),[self.id]);assert.equal(x.config(a).exits[0].network,null);assert.equal(x.config(a).exits[0].source,'self');
 assert.deepEqual(x.config(b).exits,before.exits);assert.equal(x.b.managedExits.stock(second.id).data.state,'assigned');
 const revoked=x.b.listExits(a.u).find(e=>e.source==='managed').network;
 assert.equal(revoked.authority.credentialRevocation,'pending-upstream');assert.equal(revoked.authority.existingConnections,'unknown');
 assert.equal(x.config(b).exits[0].network.exitPolicy.crossExitFailover,false);
});
test('same IP never permits sharing a previously delivered credential with another user',t=>{
 const x=fixture(t),a=x.customer('one@example.test'),b=x.customer('two@example.test');const first=x.stock('same'),second=x.stock('same');
 x.assign(first,a);assert.throws(()=>x.assign(second,b),/交付/);assert.equal(x.config(b).exits.length,0);
});
test('network terms are snapshotted at purchase and survive restart; edits affect new orders only',t=>{
 const x=fixture(t),p=x.b.plans().find(p=>p.id==='bundle');
 const policy={monthlyBytes:50000000000,rateMbps:20,connections:40,video:'allowed',downloads:'allowed',overage:'suspend',existingConnections:'grace',graceSeconds:30};
 x.b.plan(x.admin,{...p,managedNetworkPolicy:policy});const a=x.customer('one@example.test');x.assign(x.stock('one'),a);
 x.b.plan(x.admin,{...p,managedNetworkPolicy:{...policy,rateMbps:10,downloads:'excluded'}});
 assert.deepEqual(x.config(a).exits[0].network.policy,policy);
 const other=new Store(x.s.folder);try{const b=new Business(other);assert.deepEqual(b.listExits(a.u)[0].network.policy,policy)}finally{other.close()}
 assert.equal(x.b.plans().find(p=>p.id==='bundle').managedNetworkPolicy.rateMbps,10);
 const legacy={...p};delete legacy.managedNetworkPolicy;x.b.plan(x.admin,legacy);assert.equal(x.b.plans().find(p=>p.id==='bundle').managedNetworkPolicy.rateMbps,10);
});
test('invalid, ambiguous or executable policy values fail before plan mutation',t=>{
 const x=fixture(t),p=x.b.plans().find(p=>p.id==='bundle'),before=x.b.plans();
 for(const policy of [null,[],{rateMbps:-1},{connections:0},{monthlyBytes:Infinity},{monthlyBytes:1.2},{video:'block-everything'},{existingConnections:'grace'},{existingConnections:'disconnect',graceSeconds:5},{script:'bad'}]){
  assert.throws(()=>x.b.plan(x.admin,{...p,managedNetworkPolicy:policy}));assert.deepEqual(x.b.plans(),before);
 }
 assert.throws(()=>x.b.plan(x.customer('one@example.test').u,{...p,managedNetworkPolicy:{}}),/管理员/);
});
test('client renders unknown instead of zero and discloses pending upstream revocation',()=>{
 const context=vm.createContext({});vm.runInContext(readFileSync(new URL('../public/managed-network.js',import.meta.url),'utf8'),context);
 const html=context.managedNetworkHTML({entitlement:'revoked',policy:networkPolicy()});
 assert.match(html,/上游停用待执行/);assert.match(html,/已用流量、当前连接数：未知/);assert.match(html,/未接入/);assert.doesNotMatch(html,/0 GB|0 个|全部正常/);
 assert.match(context.networkTermsHTML({rateMbps:'<script>'}),/&lt;script&gt;/);
 assert.match(context.managedNetworkHTML(null),/状态未接入/);
});

test('managed credentials cannot be anonymous or disguised by ignored protocol fields',t=>{
 const x=fixture(t),base={name:'fixture',expectedIPv4:'203.0.113.9',testOnly:true};
 for(const proxy of [
  {type:'socks5',password:'without-user'},
  {type:'http',username:'without-password'},
  {type:'ss',password:'same',username:'fake-new-user'},
  {type:'vless',uuid:'id',token:'fake-new-token'},
 ])assert.throws(()=>x.b.managedExits.save(x.admin,{...base,provider:{proxies:[{name:'entry',server:'127.0.0.1',port:31000,...proxy}]}}),/凭据/);
});


test('client distinguishes measured usage, revoked draining and unknown service health',()=>{
 const context=vm.createContext({});vm.runInContext(readFileSync(new URL('../public/managed-network.js',import.meta.url),'utf8'),context);
 const html=context.managedNetworkHTML({entitlement:'revoked',policy:networkPolicy({overage:'suspend',existingConnections:'grace',graceSeconds:1}),authority:{enforced:true,credentialRevocation:'confirmed',existingConnections:'draining'},usage:{state:'measured',uploadBytes:123,downloadBytes:456,connections:1,period:'2026-12',measuredAt:Date.now()},diagnostics:[{stage:'client-entry',state:'observed'}]});
 assert.match(html,/已有连接宽限中/);assert.match(html,/上传 123 字节/);assert.match(html,/当前 1 个连接/);assert.match(html,/Claude 状态未知/);assert.doesNotMatch(html,/全部正常|真实 IP 已隐藏/);
});

test('browser reports target denial without implying all-network outage and expires old evidence',()=>{
 const context=vm.createContext({});vm.runInContext(readFileSync(new URL('../public/managed-network.js',import.meta.url),'utf8'),context);
 const network={entitlement:'active',authority:{enforced:true},usage:{state:'measured'},diagnostics:[{stage:'exit-target',state:'http-denied',httpStatus:403,measuredAt:Date.now()}]};
 assert.match(context.managedNetworkHTML(network),/目标拒绝或限流，不等于全网断线/);network.diagnostics[0].measuredAt-=90000;assert.match(context.managedNetworkHTML(network),/Claude 状态未知/);
});
test('already-rendered browser diagnostics expire without receiving another response',()=>{
 const context=vm.createContext({});vm.runInContext(readFileSync(new URL('../public/managed-network.js',import.meta.url),'utf8'),context);
 let removed=false;const element={textContent:'old result',getAttribute:()=> '1700000015000',removeAttribute:()=>{removed=true}},root={querySelectorAll:()=>[element]};
 context.expireManagedNetworkDiagnostics(root,1700000014999);assert.equal(element.textContent,'old result');assert.equal(removed,false);
 context.expireManagedNetworkDiagnostics(root,1700000015000);assert.match(element.textContent,/当前入口、出口与 Claude 状态未知/);assert.equal(removed,true);
});
test('browser displays fixed upstream failure independently of an untested Claude target',()=>{
 const context=vm.createContext({});vm.runInContext(readFileSync(new URL('../public/managed-network.js',import.meta.url),'utf8'),context);
 const now=Date.now(),network={entitlement:'active',authority:{enforced:true},usage:{state:'measured',measuredAt:now},diagnostics:[{stage:'entry-exit',state:'upstream-denied',measuredAt:now},{stage:'exit-target',state:'upstream-unavailable',measuredAt:now}]};
 assert.match(context.managedNetworkHTML(network),/固定上游拒绝或未完成握手，未回退直连/);assert.match(context.managedNetworkHTML(network),/尚未完成 Claude 探测/);
 network.diagnostics[0].state='upstream-connected';assert.match(context.managedNetworkHTML(network),/已建立固定上游 TLS 隧道，公网 IP 仍需核验/);
 network.authority.enforced=false;assert.doesNotMatch(context.managedNetworkHTML(network),/已建立固定上游 TLS 隧道/);
});
