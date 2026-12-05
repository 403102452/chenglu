import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {localForwardingLoop} from '../src/forwarding-policy.mjs';
import {createIngress} from '../src/server.mjs';
import {IngressStore} from '../src/store.mjs';

test('known self-reference rejects direct, wildcard and loopback aliases without rejecting remote same-port exits',()=>{
 const base={destinationIPv4:'8.8.4.4',destinationPort:443,host:'8.8.4.4',port:443,localIPv4:['8.8.4.4']};
 assert(localForwardingLoop(base));assert(localForwardingLoop({...base,host:'0.0.0.0'}));
 assert(localForwardingLoop({...base,host:'127.0.0.1',destinationIPv4:'127.0.0.2'}));
 assert(localForwardingLoop({...base,host:'0.0.0.0',destinationIPv4:'127.0.0.1'}));
 assert(!localForwardingLoop({...base,destinationPort:8443}));
 assert(!localForwardingLoop({...base,host:'0.0.0.0',destinationIPv4:'1.1.1.1'}));
 assert(!localForwardingLoop({...base,host:'8.8.8.8',destinationIPv4:'1.1.1.1'}));
 assert(!localForwardingLoop({...base,port:0}));
});
test('executor rejects fixed upstream pointing at itself before opening a listener or authenticating',()=>{
 const folder=mkdtempSync(join(tmpdir(),'chenglu-cycle-')),store=new IngressStore(folder);
 try {
   const base={store,host:'0.0.0.0',port:18443,egressIPv4:'8.8.4.4',tls:{key:'unused',cert:'unused'},upstream:{host:'8.8.4.4',port:18443}};
   assert.throws(()=>createIngress(base),/cannot reference/);
   assert.throws(()=>createIngress({...base,host:'127.0.0.1',egressIPv4:'127.0.0.1',upstream:{host:'127.0.0.2',port:18443}}),/cannot reference/);
 }finally{store.close();rmSync(folder,{recursive:true,force:true})}
});
