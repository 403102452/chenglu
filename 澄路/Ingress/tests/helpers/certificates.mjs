import {execFileSync} from 'node:child_process';
import {writeFileSync,readFileSync,chmodSync,readdirSync} from 'node:fs';
import {join} from 'node:path';
import {X509Certificate} from 'node:crypto';
export function certificates(folder){
 const run=args=>execFileSync('openssl',args,{cwd:folder,stdio:'ignore'});
 run(['req','-x509','-newkey','rsa:2048','-nodes','-keyout','ca.key','-out','ca.pem','-days','2','-subj','/CN=Chenglu isolated CA']);
 for(const name of ['server','client','other']){
  run(['req','-new','-newkey','rsa:2048','-nodes','-keyout',name+'.key','-out',name+'.csr','-subj','/CN='+name]);
  writeFileSync(join(folder,name+'.ext'),'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage='+ (name==='server'?'serverAuth\nsubjectAltName=DNS:ingress.test,IP:127.0.0.1':'clientAuth')+'\n');
  run(['x509','-req','-in',name+'.csr','-CA','ca.pem','-CAkey','ca.key','-CAcreateserial','-out',name+'.pem','-days','1','-extfile',name+'.ext']);
 }
 for(const name of readdirSync(folder))chmodSync(join(folder,name),0o600);
 const file=name=>join(folder,name),pin=name=>new X509Certificate(readFileSync(file(name+'.pem'))).fingerprint256.replaceAll(':','').toLowerCase();
 return {file,pin,client:{transport:'mtls',host:'127.0.0.1',serverName:'ingress.test',caFile:file('ca.pem'),certFile:file('client.pem'),keyFile:file('client.key'),serverCertificateSHA256:pin('server')}};
}
