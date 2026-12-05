// Synthetic, loopback-only fixture. Drops the first committed create response.
import {mkdtempSync,writeFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createServer} from '../Business/src/server.mjs';
const folder=mkdtempSync(join(tmpdir(),'chenglu-ticket-ui-')),app=createServer({folder,port:0}),password='Ticket-UI-fixture-only-2026';
const user=app.business.createUser({email:'ticket-ui@example.test',password});app.business.accept(user,{version:app.business.agreement,accepted:true});
let dropped=false;const handler=app.server.listeners('request')[0];app.server.removeAllListeners('request');
app.server.on('request',(req,res)=>{if(!dropped&&req.method==='POST'&&req.url==='/api/tickets'){res.end=()=>{dropped=true;req.socket.destroy();return res}}handler(req,res)});
app.server.listen(0,'127.0.0.1',()=>{const url='http://127.0.0.1:'+app.server.address().port+'/#tickets';writeFileSync('test-output/ticket-ui-fixture.json',JSON.stringify({folder,url,email:user.email,userID:user.id,password},null,2),{mode:0o600});console.log(url)});
function stop(){app.server.closeAllConnections();app.server.close(()=>{const tickets=app.store.records('ticket',user.id);writeFileSync('test-output/ticket-ui-result.json',JSON.stringify({responseDropped:dropped,tickets:tickets.map(t=>({id:t.id,state:t.data.state,rating:t.data.rating,messages:t.data.messages.length})),createAudit:app.store.all("SELECT * FROM audit WHERE action='ticket.create'").length},null,2));app.store.close();rmSync(folder,{recursive:true,force:true});process.exit(0)})}
process.on('SIGINT',stop);process.on('SIGTERM',stop);
