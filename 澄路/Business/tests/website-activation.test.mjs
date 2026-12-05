import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {readFileSync} from 'node:fs';
import {randomUUID} from 'node:crypto';

function page(){
 const posted=[],fetches=[],delays=[],stored=[],listeners=new Map();let submit;
 const button={disabled:false},result={textContent:'',focus(){}},authority={textContent:''};
 const form={elements:{code:{value:'CL-'+'A'.repeat(48)}},querySelector:()=>button,addEventListener:(name,fn)=>{submit=fn},reset(){this.elements.code.value=''}};
 const window={webkit:{messageHandlers:{chengluBusiness:{postMessage:v=>posted.push(v)}}},addEventListener:(k,v)=>listeners.set(k,v),removeEventListener:k=>listeners.delete(k)};
 const storage={setItem:(...args)=>stored.push(args),removeItem(){}};
 const ctx=vm.createContext({window,document:{querySelector:s=>({'#activation':form,'#result':result,'#authority':authority})[s]},crypto:{randomUUID},localStorage:storage,sessionStorage:storage,
  setTimeout:(_,ms)=>{delays.push(ms);return delays.length},clearTimeout(){},Error,
  fetch:async path=>{fetches.push(path);return {json:async()=>({data:{website:'https://authority.invalid'}})}}});
 for(const file of ['device-binding.js','website-gateway.js'])vm.runInContext(readFileSync(new URL('../public/'+file,import.meta.url),'utf8'),ctx);
 return {posted,fetches,delays,stored,form,result,button,submit:()=>submit({preventDefault(){}}),reply:detail=>listeners.get('chenglu-device-saved')?.({detail})};
}
const drain=()=>new Promise(resolve=>setImmediate(resolve));
async function ready(x){const message=x.posted.at(-1);assert.equal(message.type,'deviceBindingReady');x.reply({requestId:message.requestId,ok:true,installation:'mac-'+'a'.repeat(64)});await drain();}

test('website activation uses native code-only command and no web credential response',async()=>{
 const x=page(),done=x.submit();await ready(x);const activation=x.posted.at(-1);
 assert.equal(activation.type,'websiteActivate');assert.deepEqual(Object.keys(activation.data).sort(),['code','requestKey']);assert.equal(x.button.disabled,true);
 assert.equal(x.delays.at(-1),240000);x.reply({requestId:'wrong',ok:true});await drain();assert.equal(x.form.elements.code.value.startsWith('CL-'),true);
 x.reply({requestId:activation.requestId,ok:true});await done;
 assert.equal(x.form.elements.code.value,'');assert.equal(x.button.disabled,false);assert.match(x.result.textContent,/设备凭据已保存/);
 assert.deepEqual(x.fetches,['/api/public']);assert.deepEqual(x.stored,[]);
});
test('native save failure retains same activation request for explicit retry',async()=>{
 const x=page();let done=x.submit();await ready(x);const first=x.posted.at(-1);
 x.reply({requestId:first.requestId,ok:false,error:'Keychain denied'});await done;assert.match(x.result.textContent,/Keychain denied/);
 done=x.submit();await ready(x);const retry=x.posted.at(-1);assert.equal(retry.data.requestKey,first.data.requestKey);
 x.reply({requestId:retry.requestId,ok:true});await done;assert.deepEqual(x.stored,[]);assert.deepEqual(x.fetches,['/api/public']);
});
test('active protection refusal stops activation before native request or public HTTP',async()=>{
 const x=page(),done=x.submit();x.reply({requestId:x.posted[0].requestId,ok:false,error:'enter blocked state'});await done;
 assert.equal(x.posted.length,1);assert.match(x.result.textContent,/blocked/);assert.deepEqual(x.fetches,['/api/public']);assert.equal(x.button.disabled,false);
});
