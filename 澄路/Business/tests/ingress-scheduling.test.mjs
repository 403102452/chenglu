import test from 'node:test';
import assert from 'node:assert/strict';
import {IngressProvisioning} from '../src/ingress-provisioning.mjs';
import {Fault} from '../src/service.mjs';
const turn=()=>new Promise(r=>setImmediate(r));
const latch=()=>{let release;const promise=new Promise(r=>release=r);return {promise,release}};
function fixture(t,count=14){
 const jobs=new Map(Array.from({length:count},(_,i)=>['job-'+i,{id:'job-'+i,owner:'customer-'+i,data:{createdAt:i,cancelled:false,state:'active',receipt:{expires:1000+i}}}]));
 const s={records:()=>[...jobs.values()],recordByID:(_,id)=>jobs.get(id),record:(_,id,owner,data)=>jobs.set(id,{id,owner,data})};
 const bridge=new IngressProvisioning({s,commerce:{settleReadyRefunds(){}}},{directory:'/tmp/unused-ingress-fixture',server:'127.0.0.1',port:12345,expectedIPv4:'203.0.113.7'});
 bridge.desired=id=>({r:jobs.get(id),active:!jobs.get(id).data.cancelled});
 t.after(async()=>{bridge.testRelease?.();await bridge.stop()});return {bridge,jobs};
}
test('six jobs maximum; revocation overtakes queued renewals and expiring leases precede new grants',async t=>{
 const {bridge,jobs}=fixture(t);const gate=latch();bridge.testRelease=gate.release;let active=0,maximum=0;const order=[];
 jobs.get('job-0').data.receipt=null;
 bridge.syncJob=async id=>{order.push(id);maximum=Math.max(maximum,++active);await gate.promise;active--};
 const cycle=bridge.reconcile();await turn();assert.equal(active,6);assert(!order.includes('job-0'));
 jobs.get('job-13').data.cancelled=true;gate.release();await cycle;
 assert.equal(order[6],'job-13');assert.equal(order.at(-1),'job-0');assert.equal(new Set(order).size,14);assert.equal(maximum,6);
});
test('overlapping triggers and direct sync cannot overlap a job; stop drains pending RPCs',async t=>{
 const {bridge}=fixture(t,1),gate=latch();bridge.testRelease=gate.release;let calls=0,stopped=false;
 bridge.syncJob=async()=>{calls++;await gate.promise};
 const first=bridge.reconcile(),second=bridge.reconcile(),third=bridge.sync('job-0');
 for(let i=0;i<100;i++)bridge.schedule();await turn();assert.equal(calls,1);
 const stop=bridge.stop().then(()=>stopped=true);await turn();assert.equal(stopped,false);
 gate.release();await Promise.all([first,second,third,stop]);await turn();assert.equal(calls,1);assert(stopped);
});
test('controller outage bounds dispatch to six and POST kicks respect retry cooldown',async t=>{
 const {bridge,jobs}=fixture(t,100);let calls=0;
 bridge.syncJob=async()=>{calls++;throw Error('private-controller-fixture')};
 await bridge.reconcile();assert.equal(calls,6);
 for(let i=0;i<100;i++)bridge.schedule();await turn();assert.equal(calls,6);assert(bridge.retryAfter>Date.now());
 assert(!JSON.stringify([...jobs.values()]).includes('private-controller-fixture'));
});
test('one invalid user receipt does not prevent other users from renewing',async t=>{
 const {bridge}=fixture(t);const complete=[];
 bridge.syncJob=async id=>{if(id==='job-0')throw new Fault(409,'fixture bad binding');complete.push(id)};
 await bridge.reconcile();assert.equal(complete.length,13);assert.equal(bridge.get('job-0').data.receipt,null);
});
test('business mutation during an active cycle schedules exactly one follow-up',async t=>{
 const {bridge}=fixture(t,1),gate=latch();bridge.testRelease=gate.release;let calls=0;
 bridge.syncJob=async()=>{if(++calls===1)await gate.promise};
 const cycle=bridge.reconcile();for(let i=0;i<40;i++)bridge.schedule();gate.release();await cycle;
 await new Promise(r=>setTimeout(r,20));assert.equal(calls,2);
});
