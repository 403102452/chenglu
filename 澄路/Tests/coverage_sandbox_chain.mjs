import assert from 'node:assert/strict';
import {writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {promisify} from 'node:util';
import {execFile} from 'node:child_process';
import {fixture} from './coverage_sandbox_fixture.mjs';
const x=await fixture();
try{
 await new Promise(r=>x.server.listen(0,'127.0.0.1',r));const file=join(x.folder,'native-fixture.json');
 writeFileSync(file,JSON.stringify({origin:'http://127.0.0.1:'+x.server.address().port,deviceID:x.device.deviceId,keyPEM:x.s.keys.publicKey,token:x.device.deviceToken,receipt:x.receipt,reportID:x.report,sourceDigest:x.source,generation:x.status.generation,mode:'local-sandbox',waitNanoseconds:20100000000}),{mode:0o600});
 let result;try{result=await promisify(execFile)('.build/coverage-chain-tests',[file],{timeout:60000,maxBuffer:1048576})}catch{throw Error('Native local sandbox chain failed; credential-bearing fixture output withheld')}
 for(const line of result.stdout.split('\n'))if(line.startsWith('PASS '))console.log(line);
 const records=x.s.records('claude-coverage');assert.equal(records.length,1);assert.equal(records[0].data.state,'stopped');assert.equal(x.d.meta(records[0].id).data.sequence,2);
 const samples=x.s.records('native-coverage-sample').sort((a,b)=>a.data.sequence-b.data.sequence);assert.deepEqual(samples.map(r=>[r.data.sequence,r.data.accepted]),[[0,true],[1,true],[2,false]]);
 const claim=x.c.claim(x.u,{coverageId:records[0].id,occurredAt:records[0].data.startsAt+1000,reason:'Synthetic native handoff refund',requestKey:'synthetic-native-refund',confirmTest:true});
 const review={id:claim.id,decision:'approve',reason:'Synthetic evidence reviewed',confirmTest:true,evidenceVerified:true};const done=x.c.review(x.admin,review);assert.equal(done.state,'refunded');assert.equal(x.c.review(x.admin,review).refundId,done.refundId);assert.equal(x.s.records('refund').length,1);
 console.log('PASS real native sandbox ledger has one enrollment, pulse and stop; replay never extends twice');
 console.log('PASS native sandbox coverage reaches the existing single-settlement refund and ticket workflow');
}finally{await x.cleanup()}
