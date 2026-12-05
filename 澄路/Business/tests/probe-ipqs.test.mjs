import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import tls from 'node:tls';
import {mkdtempSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {execFileSync} from 'node:child_process';
import {createProbeIPQSFetcher,validateProbeProxy} from '../src/probe-ipqs.mjs';
const url='https://ipqualityscore.com/api/json/ip/fixture-ipqs-key-123456/8.8.8.8?strictness=1&allow_public_access_points=true&lighter_penalties=true';
const credential='scan:11111111-1111-1111-1111-111111111111';
async function fixture(t,hostname='ipqualityscore.com'){
 const folder=mkdtempSync(join(tmpdir(),'chenglu-ipqs-tls-'));
 execFileSync(resolve('../澄路官网/.venv/bin/python'),['-B','-c',`import sys,datetime
from pathlib import Path
from cryptography import x509
from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives import hashes,serialization
from cryptography.hazmat.primitives.asymmetric import rsa
p=Path(sys.argv[1]);key=rsa.generate_private_key(65537,2048);name=x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,sys.argv[2])]);now=datetime.datetime.utcnow()
c=x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key()).serial_number(x509.random_serial_number()).not_valid_before(now-datetime.timedelta(minutes=1)).not_valid_after(now+datetime.timedelta(days=1)).add_extension(x509.SubjectAlternativeName([x509.DNSName(sys.argv[2])]),False).add_extension(x509.BasicConstraints(ca=True,path_length=None),True).sign(key,hashes.SHA256())
(p/'key.pem').write_bytes(key.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()));(p/'key.pem').chmod(0o600);(p/'cert.pem').write_bytes(c.public_bytes(serialization.Encoding.PEM))`,folder,hostname],{stdio:'pipe'});
 const ca=readFileSync(join(folder,'cert.pem')),context=tls.createSecureContext({key:readFileSync(join(folder,'key.pem')),cert:ca}),sockets=new Set(),seen=[];let mode='ok';
 const inner=http.createServer((req,res)=>{seen.push({stage:'tls',path:req.url,headers:req.headers});
  if(mode==='held')return;
  if(mode==='redirect'){res.writeHead(302,{Location:'https://elsewhere.invalid/'});res.end();return}
  if(mode==='oversized'){res.end('x'.repeat(32769));return}
  if(mode==='empty'){res.writeHead(204);res.end();return}
  res.setHeader('Content-Type','application/json');res.end(JSON.stringify({success:true,fixture:true}));
 });
 const proxy=http.createServer();proxy.on('connect',(req,socket,head)=>{
  seen.push({stage:'connect',path:req.url,headers:req.headers});sockets.add(socket);socket.on('error',()=>{});
  assert.equal(head.length,0);assert.equal(req.url,'ipqualityscore.com:443');assert.equal(req.headers['proxy-authorization'],'Basic '+Buffer.from(credential).toString('base64'));
  if(mode==='reject'){socket.end('HTTP/1.1 407 Rejected\r\nContent-Length: 0\r\n\r\n');return}
  socket.write('HTTP/1.1 200 Connection established\r\n\r\n');const secure=new tls.TLSSocket(socket,{isServer:true,secureContext:context});sockets.add(secure);secure.on('error',()=>{});inner.emit('connection',secure);
 });
 await new Promise(r=>proxy.listen(0,'127.0.0.1',r));
 t.after(async()=>{for(const s of sockets)s.destroy();inner.closeAllConnections();proxy.closeAllConnections();await new Promise(r=>proxy.close(r));rmSync(folder,{recursive:true,force:true})});
 return {fetcher:createProbeIPQSFetcher({ca}),untrusted:createProbeIPQSFetcher(),proxy:{port:proxy.address().port,credential},seen,mode:x=>mode=x,sockets};
}
test('real Node IPQS transport uses authenticated loopback CONNECT then verified TLS for fixed host',async t=>{
 const x=await fixture(t),response=await x.fetcher(url,{signal:AbortSignal.timeout(3000)},x.proxy);assert.equal(response.status,200);assert.equal((await response.json()).fixture,true);assert.equal(x.seen.length,2);
 assert.equal(x.seen[0].headers.authorization,undefined);assert.equal(x.seen[1].headers['proxy-authorization'],undefined);assert.equal(x.seen[1].headers.host,'ipqualityscore.com');assert.equal(x.seen[1].path,new URL(url).pathname+new URL(url).search);
});
test('proxy failure, TLS verification failure and excess body fail closed',async t=>{
 const x=await fixture(t);await assert.rejects(x.untrusted(url,{},x.proxy),/transport unavailable/);assert.equal(x.seen.filter(x=>x.stage==='tls').length,0);
 x.mode('reject');await assert.rejects(x.fetcher(url,{},x.proxy));
 x.mode('oversized');await assert.rejects(x.fetcher(url,{},x.proxy));
});
test('redirect and empty response are returned without following or crashing',async t=>{
 const x=await fixture(t);x.mode('redirect');assert.equal((await x.fetcher(url,{},x.proxy)).status,302);assert.equal(x.seen.filter(x=>x.stage==='connect').length,1);
 x.mode('empty');assert.equal((await x.fetcher(url,{},x.proxy)).status,204);
});
test('caller cancellation closes outstanding TLS connection',async t=>{
 const x=await fixture(t);x.mode('held');const control=new AbortController();const pending=x.fetcher(url,{signal:control.signal},x.proxy);setTimeout(()=>control.abort(),80);await assert.rejects(pending);await new Promise(r=>setTimeout(r,30));assert([...x.sockets].every(s=>s.destroyed||s.readableEnded));
});
test('invalid proxy and non-IPQS destinations cannot initiate a connection',async()=>{
 for(const p of [{port:443,credential},{port:12345,credential:'x\r\nHeader:x'},{port:12345,credential,host:'external.example'}])assert.throws(()=>validateProbeProxy(p));
 const fetcher=createProbeIPQSFetcher(),proxy={port:12345,credential};
 for(const target of [url.replace('https:','http:'),url.replace('ipqualityscore.com','attacker.invalid'),url.replace('/api/json/ip/','/other/'),url+'&next=https://evil.invalid',url+'#fragment'])await assert.rejects(fetcher(target,{},proxy),/目标无效/);
});

test('even a trusted certificate for another hostname cannot receive the IPQS key',async t=>{
 const x=await fixture(t,'other.invalid');await assert.rejects(x.fetcher(url,{},x.proxy));assert.equal(x.seen.filter(x=>x.stage==='tls').length,0);
});
