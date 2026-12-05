import test from 'node:test';
import assert from 'node:assert/strict';
import {networkDiagnostics,entryExitStates} from '../src/network-diagnostics.mjs';
test('diagnostic projection strips arbitrary text and expires each stage independently',()=>{
 const now=1700000000000,raw={clientEntry:{state:'observed',measuredAt:now-90000},entryExit:{state:'same-host',measuredAt:now},exitTarget:{state:'http-denied',httpStatus:403,measuredAt:now-60000,body:'PRIVATE',url:'PRIVATE'}};
 const v=networkDiagnostics(raw,now);assert.equal(v.clientEntry.state,'unknown');assert.equal(v.entryExit.state,'same-host');assert.deepEqual(v.exitTarget,{state:'http-denied',httpStatus:403,measuredAt:now-60000});assert.ok(!JSON.stringify(v).includes('PRIVATE'));
 for(const changes of [{measuredAt:now+1},{measuredAt:now-90000},{measuredAt:NaN},{state:'network-down'},{httpStatus:200},{httpStatus:'403'}])assert.equal(networkDiagnostics({...raw,exitTarget:{...raw.exitTarget,...changes}},now).exitTarget.state,'unknown');
 for(const raw of [null,[],false,'PRIVATE'])assert.equal(networkDiagnostics(raw,now).exitTarget.state,'unknown');
});

test('fixed-upstream observations retain enum and time only, never target success or secrets',()=>{
 const now=1700000000000;
 for(const state of entryExitStates){const raw={entryExit:{state,measuredAt:now,username:'PRIVATE',host:'PRIVATE'},exitTarget:{state:'upstream-unavailable',measuredAt:now,headers:'PRIVATE'}};
  const v=networkDiagnostics(raw,now);assert.deepEqual(v.entryExit,{state,measuredAt:now});assert.deepEqual(v.exitTarget,{state:'upstream-unavailable',measuredAt:now});assert(!JSON.stringify(v).includes('PRIVATE'));
  assert.equal(networkDiagnostics(raw,now+90000).entryExit.state,'unknown');assert.equal(networkDiagnostics(raw,now-1).entryExit.state,'unknown');
 }
 assert.equal(networkDiagnostics({entryExit:{state:'anything',measuredAt:now}},now).entryExit.state,'unknown');
});
