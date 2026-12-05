// Actual mTLS facade and executor; test-only loopback target exception.
import net from 'node:net';
import {mkdirSync} from 'node:fs';
import {join} from 'node:path';
import {IngressStore} from '../../澄路/Ingress/src/store.mjs';
import {createIngress} from '../../澄路/Ingress/src/server.mjs';
import {listenControl} from '../../澄路/Ingress/src/control.mjs';
import {listenRemoteControl} from '../../澄路/Ingress/src/remote-control.mjs';
import {certificates} from '../../澄路/Ingress/tests/helpers/certificates.mjs';
const folder=process.argv[2],keys=join(folder,'keys');mkdirSync(keys,{mode:0o700});const cert=certificates(keys),store=new IngressStore(join(folder,'data')),sockets=new Set();
const target=net.createServer(s=>{sockets.add(s);s.on('error',()=>{});s.on('close',()=>sockets.delete(s));s.pipe(s)});await new Promise(r=>target.listen(0,'127.0.0.1',r));
const ingress=createIngress({store,egressIPv4:'127.0.0.1',allowLoopbackTargets:true,maintenanceMs:25});await ingress.listen();const local=await listenControl(ingress);
const remote=await listenRemoteControl({dataDirectory:store.folder,host:'127.0.0.1',port:0,tls:{ca:cert.file('ca.pem'),cert:cert.file('server.pem'),key:cert.file('server.key')},clientCertificateSHA256:[cert.pin('client')]});
process.stdout.write(JSON.stringify({port:ingress.server.address().port,target:target.address().port,control:{...cert.client,port:remote.server.address().port}})+'\n');
let closing=false;async function close(){if(closing)return;closing=true;await remote.close();await local.close();await ingress.close();for(const s of sockets)s.destroy();await new Promise(r=>target.close(r));store.close();process.exit(0)}
process.stdin.resume();process.stdin.on('end',close);process.on('SIGTERM',close);
