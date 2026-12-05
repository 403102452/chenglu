// Isolated local UI fixture; fake credentials and disposable synthetic images only.
import {mkdtempSync,writeFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createServer} from '../Business/src/server.mjs';
import png from '../Business/src/vendor/pngjs-7.0.0/lib/png.js';
const folder=mkdtempSync(join(tmpdir(),'chenglu-attachment-ui-')),app=createServer({folder,port:0});
const password='Attachment-UI-fixture-only-2026',user=app.business.createUser({email:'attachment-ui@example.test',password});app.business.accept(user,{version:app.business.agreement,accepted:true});
const bitmap=new png.PNG({width:320,height:180});for(let n=0;n<bitmap.data.length;n+=4){bitmap.data[n]=30;bitmap.data[n+1]=120;bitmap.data[n+2]=180;bitmap.data[n+3]=255}
writeFileSync(join(folder,'valid-shot.png'),png.PNG.sync.write(bitmap));writeFileSync(join(folder,'fake-shot.png'),Buffer.from('89504e470d0a1a0a','hex'));
app.server.listen(0,'127.0.0.1',()=>{const url='http://127.0.0.1:'+app.server.address().port+'/#tickets';writeFileSync('test-output/attachment-ui-fixture.json',JSON.stringify({folder,url,email:user.email,password},null,2),{mode:0o600});console.log(JSON.stringify({url,folder}))});
function stop(){app.server.closeAllConnections();app.server.close(()=>{writeFileSync('test-output/attachment-ui-result.json',JSON.stringify({tickets:app.store.records('ticket',user.id).map(t=>({id:t.id,state:t.data.state,attachments:t.data.messages.flatMap(m=>m.attachments||[])})),attachments:app.store.records('attachment',user.id).map(a=>({id:a.id,name:a.data.name,image:a.data.image,sha256:a.data.sha256})),discardAudits:app.store.all("SELECT * FROM audit WHERE action='attachment.discard'").length},null,2));app.store.close();rmSync(folder,{recursive:true,force:true});process.exit(0)})}
process.on('SIGINT',stop);process.on('SIGTERM',stop);
