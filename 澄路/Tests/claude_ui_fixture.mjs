// Isolated UI fixture only. Never imported by the application server or package.
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import {createServer} from '../Business/src/server.mjs';
import {hash} from '../Business/src/store.mjs';
const folder=mkdtempSync(join(tmpdir(),'chenglu-claude-ui-')),generation=randomUUID();
const app=createServer({folder,port:0,handoffOptions:{deviceID:()=>device.deviceId},protection:async()=>({phase:'protected',mode:'protected',owner:process.getuid(),firewallLoaded:true,ipv6Blocked:true,dnsApplied:true,exitIPv4:'8.8.4.4',generation,mixedPort:18790,networkConflicts:[],networkConflictCheckedAt:Date.now()/1000-978307200,checkedAt:Date.now()/1000-978307200}),coverageOptions:{evidenceMode:'fixture',probe:async()=>({ip:'8.8.4.4',reachable:true}),fetcher:async()=>Response.json({success:true,fraud_score:12,tor:false,active_tor:false,recent_abuse:false,bot_status:false,proxy:true,vpn:true,country_code:'JP',timezone:'Asia/Tokyo',request_id:'ui-fixture'})}});
const b=app.business,s=app.store,password='Local-UI-fixture-password-42';
const admin=b.createUser({email:'reviewer@example.test',password},'admin'),user=b.createUser({email:'member@example.test',password});
b.accept(user,{version:b.agreement,accepted:true});b.accept(admin,{version:b.agreement,accepted:true});
const account=b.inventory(admin,{label:'Claude 模拟交付账号',kind:'claude-session',email:'claude-fixture@example.test',sessionKey:'sk-ant-fixture-local-demo-not-real',testOnly:true}),order=b.createOrder(user,{planId:'bundle',requestKey:'ui-fixture'});b.sandboxPay(user,{orderId:order.id,confirmTest:true});
const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id),device=b.activate(user,{code:b.revealCode(user,license.id).code,installation:'ui-fixture',name:'模拟 Mac',platform:'macos'});
b.assignAccount(admin,{licenseId:license.id,inventoryId:account.id});
app.coverage.reputation.configure(admin,{apiKey:'ui-fixture-no-real-api-key'});
await app.coverage.screen(device.deviceToken,{ip:'8.8.4.4',reportId:randomUUID(),sourceDigest:hash('no real subscription')});
app.server.listen(0,'127.0.0.1',()=>{
 console.log('Claude 保障独立演示：模拟信誉与防护，不查询 IPQS，不改变系统网络，不产生真实付款。');
 console.log('打开网址 http://127.0.0.1:'+app.server.address().port+'/#claude');
 console.log('模拟用户 member@example.test；模拟管理员 reviewer@example.test');
 console.log('两者演示密码均为 Local-UI-fixture-password-42（仅一次性测试账号）');
 console.log('按 Control+C 停止并清理本次演示数据。');
});
const cleanup=()=>app.server.close(()=>{s.close();rmSync(folder,{recursive:true,force:true});process.exit(0)});
process.on('SIGTERM',cleanup);process.on('SIGINT',cleanup);
