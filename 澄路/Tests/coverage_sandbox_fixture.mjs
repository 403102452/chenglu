// Synthetic guard/IPQS/Claude only. No host network changes or remote requests.
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import {createServer} from '../Business/src/server.mjs';
import {DeviceCoverage} from '../Business/src/device-coverage.mjs';
import {hash} from '../Business/src/store.mjs';
export async function fixture(){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-native-coverage-'));let offset=0;const now=()=>Date.now()+offset;
 const status={phase:'protected',mode:'protected',owner:process.getuid(),firewallLoaded:true,ipv6Blocked:true,dnsApplied:true,exitIPv4:'1.1.1.1',generation:randomUUID(),mixedPort:18790};
 const protection=async()=>({...status,networkConflicts:[],networkConflictCheckedAt:now()/1000-978307200,checkedAt:now()/1000-978307200});
 const app=createServer({folder,port:0,protection,coverageOptions:{probe:async()=>({ip:status.exitIPv4,reachable:true}),fetcher:async()=>Response.json({success:true,fraud_score:10,tor:false,active_tor:false,recent_abuse:false,bot_status:false,proxy:true,vpn:true,country_code:'JP',request_id:'synthetic-receipt'}),evidenceMode:'live'}}),b=app.business,s=app.store;b.now=now;
 const u=b.createUser({email:'native-coverage@example.test',password:'Synthetic-coverage-pass-123'}),other=b.createUser({email:'other-coverage@example.test',password:'Synthetic-coverage-pass-123'}),admin=s.get("SELECT * FROM users WHERE role='admin'");b.accept(u,{version:b.agreement,accepted:true});
 const account=b.inventory(admin,{label:'Synthetic Claude account',kind:'claude-session',email:'synthetic-claude@example.test',sessionKey:'synthetic-session-not-a-real-credential',testOnly:true});
 const order=b.createOrder(u,{planId:'bundle',requestKey:'synthetic-purchase'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});const license=s.get('SELECT * FROM licenses WHERE order_id=?',order.id);b.assignAccount(admin,{licenseId:license.id,inventoryId:account.id});
 const device=b.activate(u,{code:b.revealCode(u,license.id).code,installation:'synthetic-native-coverage-mac',name:'Synthetic Mac',platform:'macos'}),c=app.coverage,d=new DeviceCoverage(c);
 c.reputation.configure(admin,{apiKey:'synthetic-ipqs-credential-no-real-service'});
 const report=randomUUID(),source=hash('synthetic-subscription'),receipt=await c.screen(device.deviceToken,{ip:status.exitIPv4,sourceDigest:source,reportId:report}),decode=e=>JSON.parse(Buffer.from(e.payload,'base64'));
 const observe=()=>({phase:'protected',generation:status.generation.toLowerCase(),exitIPv4:status.exitIPv4,sourceDigest:source,observedAt:now(),conflictFree:true,claudeReachable:true});
 const body=()=>({requestId:randomUUID(),policyId:d.policy().id,accepted:true,orderId:order.id,accountId:account.id,receiptId:decode(receipt).id,observation:observe()});
 const call=(action,input)=>d.handle(device.deviceToken,action,input);
 const cleanup=async()=>{if(app.server.listening)await new Promise(r=>app.server.close(r));await app.ingress.stop();s.close();rmSync(folder,{recursive:true,force:true})};
 return {...app,b,s,u,other,admin,account,order,license,device,c,d,folder,status,report,source,receipt,observe,body,call,decode,now,advance:n=>offset+=n,cleanup};
}
