import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
const source=readFileSync(new URL('../Sources/Core/BrowserLoopbackCheck.swift',import.meta.url),'utf8');
const script=source.slice(source.indexOf('    <script>')+12,source.indexOf('    </script></html>'));
async function run(mode){
 const button={},status={},results={},callbacks=[];
 class Peer {
  constructor(){this.iceGatheringState='new'}
  createDataChannel(){}
  createOffer(){return mode==='hung'?new Promise(()=>{}):Promise.resolve({})}
  async setLocalDescription(){this.iceGatheringState='complete';if(mode==='normal')this.onicecandidate?.({candidate:{candidate:'candidate:1 1 udp 100 8.8.8.8 9 typ srflx'}})}
  close(){}
 }
 const sandbox={document:{getElementById:id=>id==='start'?button:id==='results'?results:status},navigator:{userAgent:'fixture'},location:{pathname:'/nonce'},window:{RTCPeerConnection:mode==='unsupported'?undefined:Peer},RTCPeerConnection:Peer,AbortSignal,setTimeout:(fn)=>setTimeout(fn,1),fetch:async(url,options)=>{
  if(url==='/nonce/result'){callbacks.push(JSON.parse(options.body));return {ok:true}}
  if(mode==='offline')throw Error('unreachable');
  return {ok:true,text:async()=>url.includes('api6')?'':'8.8.8.8'};
 }};
 vm.runInNewContext(script,sandbox);
 await button.onclick();
 assert.equal(callbacks.length,1);assert.match(status.textContent,/检查已结束/);
 assert.match(results.textContent,/IPv4：/);assert.match(results.textContent,/IPv6：/);assert.match(results.textContent,/WebRTC：/);
 if(mode==='offline')assert.match(results.textContent,/未取得出口/);
 return callbacks[0];
}
assert.equal((await run('normal')).webrtcState,'complete');
assert.equal((await run('hung')).webrtcState,'timeout');
assert.equal((await run('unsupported')).webrtcState,'unsupported');
assert.equal((await run('offline')).ipv4State,'error');
console.log('4 browser page scenarios passed: bounded hang, successful candidates, unsupported API, failed network; each returns one terminal result');
