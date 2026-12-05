// Isolated synthetic local UI fixture. No customer data or system network changes.
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createServer} from '../Business/src/server.mjs';
import {IngressStore} from '../Ingress/src/store.mjs';
import {createIngress} from '../Ingress/src/server.mjs';
import {listenControl} from '../Ingress/src/control.mjs';
const folder=mkdtempSync(join(tmpdir(),'chenglu-ingress-ui-')),store=new IngressStore(join(folder,'ingress'));
const ingress=createIngress({store,egressIPv4:'127.0.0.1'});await ingress.listen();const local=await listenControl(ingress);
const app=createServer({folder:join(folder,'business'),port:19448,requireAuthority:false,ingressOptions:{directory:store.folder,server:'127.0.0.1',port:ingress.server.address().port,expectedIPv4:'203.0.113.7'}}),b=app.business,s=app.store;
const admin=b.createUser({email:'operator@example.test',password:'Local-ui-test-54321'});s.run("UPDATE users SET role='admin' WHERE id=?",admin.id);
const adminRow=s.get('SELECT * FROM users WHERE id=?',admin.id);b.accept(adminRow,{version:b.agreement,accepted:true});
b.plan(adminRow,{...b.plans().find(p=>p.id==='bundle'),managedNetworkPolicy:{monthlyBytes:1000000000,rateMbps:10,connections:4,overage:'suspend',existingConnections:'disconnect',video:'unspecified',downloads:'unspecified'}});
const u=b.createUser({email:'customer@example.test',password:'Local-ui-test-54321'});b.accept(u,{version:b.agreement,accepted:true});const order=b.createOrder(u,{planId:'bundle',requestKey:'ui-purchase'});b.sandboxPay(u,{orderId:order.id,confirmTest:true});
app.server.listen(19448,'127.0.0.1',()=>console.log('Synthetic fixture: http://127.0.0.1:19448/#admin'));
for(const signal of ['SIGTERM','SIGINT'])process.once(signal,async()=>{await new Promise(r=>app.server.close(r));await app.ingress.stop();await local.close();await ingress.close();store.close();s.close();rmSync(folder,{recursive:true,force:true});process.exit(0)});
