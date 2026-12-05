// Test-only child: IPv4 loopback listeners, private temporary Unix socket.
import net from 'node:net';
import {fileURLToPath} from 'node:url';
import {IngressStore} from '../../澄路/Ingress/src/store.mjs';
import {createIngress} from '../../澄路/Ingress/src/server.mjs';
import {listenControl} from '../../澄路/Ingress/src/control.mjs';
const folder=process.argv[2],store=new IngressStore(folder),sockets=new Set();
const target=net.createServer(s=>{sockets.add(s);s.on('error',()=>{});s.on('close',()=>sockets.delete(s));s.pipe(s)});
await new Promise(r=>target.listen(0,'127.0.0.1',r));
const ingress=createIngress({store,egressIPv4:'127.0.0.1',allowLoopbackTargets:true,maintenanceMs:25});await ingress.listen();
const ctl=await listenControl(ingress);
process.stdout.write(JSON.stringify({port:ingress.server.address().port,target:target.address().port})+'\n');
let closing=false;async function close(){if(closing)return;closing=true;await ctl.close();await ingress.close();for(const s of sockets)s.destroy();await new Promise(r=>target.close(r));store.close();process.exit(0)}
process.stdin.resume();process.stdin.on('end',close);process.on('SIGTERM',close);
