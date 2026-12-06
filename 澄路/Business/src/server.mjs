import {ScreeningChannel} from './screening-channel.mjs';
import {ClientActivation} from './client-activation.mjs';
import {AttachmentUploads} from './attachment-uploads.mjs';
import {deviceNetworkStatus} from './network-status.mjs';
import {deviceNotifications} from './notifications.mjs';
import http from 'node:http';
import {readFileSync,existsSync,lstatSync,createReadStream,constants} from 'node:fs';
import {dirname,join,resolve} from 'node:path';
import {fileURLToPath,pathToFileURL} from 'node:url';
import {IngressProvisioning} from './ingress-provisioning.mjs';
import {Store} from './store.mjs';
import {Business,Fault} from './service.mjs';
import {Releases} from './releases.mjs';
import {AccountLogin} from './account-login.mjs';
import {AccountSecrets} from './account-secrets.mjs';
import {ClaudeHandoff} from './claude-handoff.mjs';
import {AutomaticClaudeLogin} from './automatic-claude-login.mjs';
import {ClaudeMailRelay,mailRelayPath} from './claude-mail-relay.mjs';
import {VPSProvisioning} from './vps-provisioning.mjs';
import {ClaudeCoverage} from './claude-coverage.mjs';
import {DeviceCoverage} from './device-coverage.mjs';
import {createWebsiteGateway} from './website-gateway.mjs';
const here=dirname(fileURLToPath(import.meta.url));
const types={'.html':'text/html; charset=utf-8','.js':'text/javascript; charset=utf-8','.css':'text/css; charset=utf-8'};
function defaultUpdateKey(){const file=[join(here,'../../update-public-key.b64'),join(here,'../../Resources/update-public-key.b64')].find(existsSync);return file?Buffer.from(readFileSync(file,'utf8').trim(),'base64'):null}
export function createServer({folder=process.env.CHENGLU_BUSINESS_HOME||join(here,'../../.local-business'),port=19443,updatePublicKey=defaultUpdateKey(),protection,coverageOptions={},handoffOptions={},automaticLoginOptions={},ingressOptions,requireAuthority=existsSync(join(here,'../require-website-authority'))}={}){
  // Even a dangling symlink or unreadable authority file must fail closed.
  let configured=false;try{lstatSync(join(folder,'website-authority.json'));configured=true}catch(error){if(error.code!=='ENOENT')throw error}
  if(configured)return createWebsiteGateway({folder,port});
  if(requireAuthority)throw Error('请先安装官网授权配置；此版本不提供本机测试授权');
  const store=new Store(folder),business=new Business(store),attachmentUploads=new AttachmentUploads(business);
  const releases=new Releases(store,business,updatePublicKey);
  const accountLogin=new AccountLogin(business);
  const accountSecrets=new AccountSecrets(business,{protection});
  const handoff=new ClaudeHandoff(business,accountSecrets,handoffOptions),vps=new VPSProvisioning(business);
  const mailRelay=new ClaudeMailRelay(business,handoff);
  const automaticLogin=new AutomaticClaudeLogin(business,handoff,accountSecrets,automaticLoginOptions);
  if(ingressOptions===undefined&&existsSync(join(folder,'ingress-authority.json')))ingressOptions=JSON.parse(readFileSync(join(folder,'ingress-authority.json'),'utf8'));
  const ingress=new IngressProvisioning(business,ingressOptions);
  const coverage=new ClaudeCoverage(business,{protection,...coverageOptions});
  const screeningChannel=new ScreeningChannel(business,coverage);
  const clientActivation=new ClientActivation(business);
  const deviceCoverage=new DeviceCoverage(coverage);
  const server=http.createServer(async(req,res)=>{
    const send=(status,data)=>{res.writeHead(status,{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'});res.end(JSON.stringify(data))};
    res.setHeader('X-Content-Type-Options','nosniff');res.setHeader('Referrer-Policy','no-referrer');res.setHeader('X-Frame-Options','DENY');
    res.setHeader('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'");
    try{
      const actualPort=server.address()?.port||port,host=req.headers.host;
      if(![`127.0.0.1:${actualPort}`,`localhost:${actualPort}`].includes(host))throw new Fault(403,'仅允许本机回环访问');
      const origin=req.headers.origin;if(origin&&!['http://127.0.0.1:'+actualPort,'http://localhost:'+actualPort].includes(origin))throw new Fault(403,'跨站请求被拒绝');
      const url=new URL(req.url,'http://'+host),path=url.pathname,method=req.method;
      if(method==='GET'&&['/','/device-login.html','/device-login.js','/managed-network.js','/app.js','/ticket-drafts.js','/attachment-preview.js','/attachment-upload.js','/account-secrets.js','/claude-coverage.js','/delivery.js','/device-binding.js','/style.css','/browser-test','/browser-test.js','/account-login-test','/account-login-test.js','/claude-login-simulation'].includes(path)){
        if(path==='/browser-test')res.setHeader('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self' https://api.ipify.org https://api6.ipify.org; frame-ancestors 'none'; base-uri 'none'");
        const file=path==='/'?'index.html':path==='/browser-test'?'browser-test.html':path==='/account-login-test'?'account-login-test.html':path==='/claude-login-simulation'?'claude-login-simulation.html':path.slice(1),ext=file.slice(file.lastIndexOf('.'));res.writeHead(200,{'Content-Type':types[ext],'Cache-Control':'no-store'});res.end(readFileSync(join(here,'../public',file)));return;
      }
      if(!path.startsWith('/api/'))throw new Fault(404,'页面不存在');
      if(path===mailRelayPath&&method==='POST'){
        if(req.headers.origin!==undefined)throw new Fault(403,'邮件接入口不接受浏览器来源请求');
        if(req.headers['content-type']!=='application/json')throw new Fault(415,'需要JSON请求');
        const chunks=[];let size=0;for await(const chunk of req){size+=chunk.length;if(size>16384)throw new Fault(413,'邮件消息过大');chunks.push(chunk)}
        let message;try{message=new TextDecoder('utf-8',{fatal:true}).decode(Buffer.concat(chunks))}catch{throw new Fault(400,'邮件编码无效')}
        const result=mailRelay.receive(message,req.headers);send(200,{data:result});return;
      }
      if(path==='/api/admin/updates/upload'&&method==='POST'){
        const user=business.auth((req.headers.authorization||'').replace(/^Bearer /,''));const result=await releases.upload(req,user);send(200,{data:result});return;
      }
      if(method==='GET'&&path.startsWith('/api/updates/packages/')){
        const asset=releases.asset(path.slice('/api/updates/packages/'.length)),stream=createReadStream(asset.file,{flags:constants.O_RDONLY|constants.O_NOFOLLOW});
        res.writeHead(200,{'Content-Type':'application/octet-stream','Content-Length':asset.size,'Cache-Control':'no-store'});stream.on('error',()=>res.destroy());stream.pipe(res);return;
      }
      let raw='',body={};if(['POST','PUT','PATCH'].includes(method)){if(!(req.headers['content-type']||'').startsWith('application/json'))throw new Fault(415,'需要JSON请求');for await(const chunk of req){raw+=chunk.toString('utf8');if(Buffer.byteLength(raw)>1000000)throw new Fault(413,'请求过大')}try{body=raw?JSON.parse(raw):{}}catch{throw new Fault(400,'JSON格式不正确')}if(!body||Array.isArray(body)||typeof body!=='object')throw new Fault(400,'需要JSON对象')}
      if((path==='/api/device/ai-accounts/launch'||path.startsWith('/api/client/account-login/'))&&method==='POST'){
        if(req.headers.origin!==undefined||req.headers['sec-fetch-site']!==undefined)throw new Fault(403,'自动登录仅允许原生客户端');
        const bearer=(req.headers.authorization||'').replace(/^Bearer /,'');
        if(path==='/api/device/ai-accounts/launch')send(200,{data:await automaticLogin.start(bearer,body)});
        else{const action=path.slice('/api/client/account-login/'.length);
          if(!['claim','status','mail','report'].includes(action))throw new Fault(404,'登录接口不存在');
          send(200,await (action==='claim'?automaticLogin.claim(body):action==='report'?automaticLogin.report(bearer,body):automaticLogin[action](bearer)));}
        return;
      }
      if(path.startsWith('/api/device/screening-channel/')&&method==='POST'){
        if(req.headers.origin!==undefined||req.headers['sec-fetch-site']!==undefined)throw new Fault(403,'探测通道不接受浏览器请求');
        if(Buffer.byteLength(raw)>16384)throw new Fault(413,'探测通道消息过大');
        const controller=new AbortController(),closed=()=>{if(!res.writableEnded)controller.abort()};res.once('close',closed);
        try{
          let value;
          if(path==='/api/device/screening-channel/start')value=screeningChannel.start(body);
          else if(path==='/api/device/screening-channel/finish')value=await screeningChannel.finish(body,{signal:controller.signal});
          else throw new Fault(404,'探测通道不存在');
          send(200,{data:value});return;
        }finally{res.removeListener('close',closed)}
      }
      if(path==='/api/client/activate'&&method==='POST'){
        if(req.headers.origin!==undefined||req.headers['sec-fetch-site']!==undefined)throw new Fault(403,'激活码仅由本机客户端提交');
        if(Buffer.byteLength(raw)>4096)throw new Fault(413,'激活请求过大');
        send(200,{data:clientActivation.activate(body)});return;
      }
      if(path==='/api/admin/client-licenses'&&method==='POST'){
        const admin=business.auth((req.headers.authorization||'').replace(/^Bearer /,''));
        send(200,{data:clientActivation.issue(admin,body)});return;
      }
      let result;
      if(path==='/api/health'&&method==='GET')result={ok:true,mode:business.mode,time:Date.now(),version:'0.3.0',pid:process.pid,managed:process.env.CHENGLU_AGENT_MANAGED==='1',instanceId:store.keys.instanceId,payments:'sandbox-only',productionConfigured:false,screeningChannel:'encrypted-v1'};
      else if(path==='/api/public'&&method==='GET')result={mode:business.mode,agreement:{version:business.agreement,text:'澄路本机开发验证环境。测试付款无真实资金；测试库存不提供第三方账号权益。网络防护须经本机验证后使用；彻底退出恢复普通联网。数据仅保存在本机，未配置第三方收款、服务器或域名。'},plans:business.plans(true),faq:store.records('faq').filter(r=>r.data.published).map(r=>({id:r.id,...r.data})),signingKey:store.keys.publicKey};
      else if(path==='/api/register'&&method==='POST')result={user:business.createUser(body)};
      else if(path==='/api/help'&&method==='POST')result=business.help(body);
      else if(path==='/api/login'&&method==='POST')result=business.login(body);
      else if(path==='/api/payment/callback'&&method==='POST')result=business.paymentCallback(raw,req.headers['x-payment-timestamp'],req.headers['x-payment-signature']);
      else if(path==='/api/device/browser-tests'&&method==='POST')result=business.browserTest((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/device/browser-tests/result'&&method==='POST')result=business.getBrowserTest((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/browser-tests/result'&&method==='POST')result=business.browserResult(body);
      else if(path==='/api/account-login/context'&&method==='POST')result=accountLogin.context(body);
      else if(path==='/api/account-login/complete'&&method==='POST')result=accountLogin.complete(body);
      else if(path==='/api/device/line-feedback'&&method==='POST')result=business.lineFeedback((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/device/usage'&&method==='POST')result=business.reportUsage((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(['/api/device/reputation','/api/device/screening-reputation'].includes(path)&&method==='POST')result=await coverage.screen((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path.startsWith('/api/device/coverage/')&&method==='POST'){if(req.headers.origin!==undefined||req.headers['sec-fetch-site']!==undefined)throw new Fault(403,'保障设备接口不接受浏览器来源请求');if(Buffer.byteLength(raw)>16384)throw new Fault(413,'保障请求过大');result=await deviceCoverage.handle((req.headers.authorization||'').replace(/^Bearer /,''),path.slice('/api/device/coverage/'.length),body);}
      else if(path==='/api/device/network-status'&&method==='POST')result=deviceNetworkStatus(business,(req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/device/notifications'&&method==='POST')result=deviceNotifications(business,(req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/device/preparation'&&method==='POST')result=business.preparation((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/device/ai-accounts'&&method==='GET')result=handoff.deviceAccounts((req.headers.authorization||'').replace(/^Bearer /,''));
      else if(path==='/api/device/ai-accounts/login/start'&&method==='POST')result=handoff.deviceStart((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/device/ai-accounts/login/poll'&&method==='POST')result=handoff.devicePoll((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/device/ai-accounts/login/cancel'&&method==='POST')result=handoff.deviceCancel((req.headers.authorization||'').replace(/^Bearer /,''),body);
      else if(path==='/api/device/web-login'&&method==='POST')result=handoff.deviceWebStart((req.headers.authorization||'').replace(/^Bearer /,''),body,'http://127.0.0.1:'+server.address().port);
      else if(path==='/api/device-web-login/consume'&&method==='POST')result=handoff.deviceWebConsume(body);
      else if(path==='/api/device/config'&&method==='GET')result=business.config((req.headers.authorization||'').replace(/^Bearer /,''));
      else if(path==='/api/updates/latest'&&method==='GET')result=releases.latest(url.searchParams.get('bundleID'));
      else{
        const bearer=(req.headers.authorization||'').replace(/^Bearer /,''),u=business.auth(bearer);
        const key=method+' '+path;
        const routes={
          'GET /api/admin/claude-mail-relay':()=>mailRelay.status(u),'POST /api/admin/claude-mail-relay':()=>mailRelay.configure(u,body),
          'GET /api/accounts/claude-links':()=>handoff.list(u),'POST /api/accounts/claude-links':()=>handoff.request(u,body),
          'POST /api/admin/claude-credentials':()=>handoff.rotate(u,body),
          'POST /api/admin/claude-links/simulate':()=>handoff.simulate(u,body),
          'GET /api/admin/claude-links':()=>handoff.list(u,true),'POST /api/admin/claude-links':()=>handoff.supply(u,body),
          'POST /api/accounts/claude-watch':()=>handoff.watch(bearer,body),'POST /api/accounts/claude-poll':()=>handoff.poll(bearer,body),
          'POST /api/accounts/claude-open':()=>handoff.open(bearer,body),'POST /api/accounts/claude-links/cancel':()=>handoff.cancel(u,body),
          'GET /api/admin/vps':()=>vps.list(u),'POST /api/admin/vps':()=>vps.create(u,body),'POST /api/admin/vps/export':()=>vps.export(u,body),
          'GET /api/claude/coverage':()=>coverage.list(u),'POST /api/claude/coverage':()=>coverage.enroll(u,body),
          'POST /api/claude/claims':()=>coverage.claim(u,body),'POST /api/claude/claims/appeal':()=>coverage.appeal(u,body),
          'GET /api/admin/claude':()=>coverage.list(u,true),'POST /api/admin/claude/review':()=>coverage.review(u,body),
          'GET /api/admin/reputation':()=>coverage.reputation.status(u),'POST /api/admin/reputation':()=>coverage.reputation.configure(u,body),
          'GET /api/me':()=>business.me(u),'POST /api/logout':()=>business.logout(bearer),'POST /api/password':()=>business.changePassword(u,body),'POST /api/agreement':()=>business.accept(u,body),'POST /api/contact':()=>business.contact(u,body),
          'GET /api/admin/updates':()=>releases.list(u),'POST /api/admin/updates/withdraw':()=>releases.withdraw(u,body.id),
          'POST /api/orders/upgrade-quote':()=>business.commerce.upgradeQuote(u,body),'POST /api/orders/upgrade':()=>business.commerce.createUpgrade(u,body),
          'POST /api/orders/refund-quote':()=>business.commerce.refundQuote(u,body),
          'POST /api/admin/refunds/revocation/status':()=>business.commerce.revocation.status(u,body),
          'POST /api/admin/refunds/revocation/confirm':()=>business.commerce.confirmRefundRevocation(u,body),
          'GET /api/admin/ingress':()=>ingress.list(u),'POST /api/admin/ingress/provision':()=>ingress.provision(u,body,{wait:false}),'POST /api/admin/ingress/cancel':()=>ingress.cancel(u,body,{wait:false}),'POST /api/admin/ingress/sync':async()=>{business.admin(u);ingress.schedule();return ingress.list(u)},
          'GET /api/admin/exit-stock':()=>business.managedExits.list(u),'POST /api/admin/exit-stock':()=>business.managedExits.save(u,body),
          'POST /api/admin/exit-stock/assign':()=>business.managedExits.assign(u,body),'POST /api/admin/exit-stock/revoke':()=>business.managedExits.revoke(u,body),
          'GET /api/accounts/after-sales':()=>business.afterSales.list(u),'POST /api/accounts/after-sales':()=>business.afterSales.create(u,body),
          'GET /api/admin/after-sales':()=>business.afterSales.list(u,true),'POST /api/admin/after-sales/quote':()=>business.afterSales.quote(u,body),'POST /api/admin/after-sales/review':()=>business.afterSales.review(u,body),
          'GET /api/accounts/login-tasks':()=>accountLogin.list(u),'POST /api/accounts/login/start':()=>accountLogin.start(u,body),'POST /api/accounts/login/status':()=>accountLogin.status(u,body),'POST /api/accounts/login/open':()=>accountLogin.open(u,body),'POST /api/accounts/login/cancel':()=>accountLogin.cancel(u,body),
          'POST /api/orders':()=>business.createOrder(u,body),'POST /api/orders/cancel':()=>business.cancelOrder(u,body.orderId),'POST /api/sandbox/pay':()=>business.sandboxPay(u,body),'POST /api/wallet/pay':()=>business.walletPay(u,body),'POST /api/offline':()=>business.offlineRequest(u,body),'POST /api/refunds':()=>business.requestRefund(u,body),
          'POST /api/trial':()=>business.trial(u),'POST /api/license/reveal':()=>business.revealCode(u,body.licenseId),'POST /api/devices/activate':()=>business.activate(u,body),'POST /api/devices/recover':()=>business.recoverDevice(u,body),'POST /api/devices/unbind':()=>business.unbind(u,body.deviceId),
          'GET /api/exits':()=>business.listExits(u),'POST /api/exits':()=>business.saveExit(u,body),'POST /api/exits/delete':()=>business.deleteExit(u,body.exitId),
          'GET /api/messages':()=>business.messages(u),'POST /api/messages/read':()=>business.readMessage(u,body.id),'GET /api/accounts':()=>business.accounts(u),'POST /api/accounts/reveal':()=>accountSecrets.reveal(bearer,body),
          'POST /api/accounts/secrets/refresh':()=>accountSecrets.refresh(bearer,body),'POST /api/accounts/secrets/hide':()=>accountSecrets.hide(bearer,body),
          'GET /api/tickets':()=>store.records('ticket',u.id).map(r=>({id:r.id,...r.data,created:r.created,updated:r.updated})),'POST /api/tickets':()=>business.createTicket(u,body),'POST /api/tickets/reply':()=>business.replyTicket(u,body.ticketId,body),'POST /api/tickets/state':()=>business.ticketState(u,body.ticketId,body),'POST /api/attachments':()=>business.attachment(u,body),'POST /api/attachments/read':()=>business.getAttachment(u,body.attachmentId),'POST /api/attachments/discard':()=>business.discardAttachment(u,body.attachmentId),
          ...Object.fromEntries(['begin','status','chunk','finish','cancel'].map(action=>['POST /api/attachments/'+action,()=>attachmentUploads[action](u,body)])),
          'GET /api/admin':()=>business.adminData(u),'POST /api/admin/device-transfer':()=>business.transferDevice(u,body),'POST /api/admin/users':()=>business.setUser(u,body),'POST /api/admin/plans':()=>business.plan(u,body),'POST /api/admin/offline':()=>business.reviewOffline(u,body),'POST /api/admin/refunds':()=>business.reviewRefund(u,body),'POST /api/admin/refunds/quote':()=>business.commerce.adminRefundQuote(u,body),'POST /api/admin/inventory':()=>business.inventory(u,body),'POST /api/admin/assign':()=>business.assignAccount(u,body),'POST /api/admin/replace':()=>business.replaceAccount(u,body),'POST /api/admin/faq':()=>business.saveContent(u,'faq',body),'POST /api/admin/announcements':()=>business.saveContent(u,'announcement',body)
        };
        if(!routes[key])throw new Fault(404,'接口不存在');result=await routes[key]();
        if(method==='POST'&&!path.startsWith('/api/admin/ingress'))ingress.schedule();
      }
      send(200,{data:result});
    }catch(error){send(error instanceof Fault?error.status:500,{error:error instanceof Fault?error.message:'服务操作未完成，数据事务已回滚。'})}
  });
  server.requestTimeout=15000;server.headersTimeout=10000;server.maxRequestsPerSocket=100;
  let monitor,uploadCleanup;server.on('listening',()=>{ingress.start();monitor=setInterval(()=>coverage.monitor().catch(()=>{}),20000);monitor.unref();uploadCleanup=setInterval(()=>{try{attachmentUploads.cleanup()}catch{}},60000);uploadCleanup.unref()});server.on('close',()=>{ingress.stop();clearInterval(monitor);clearInterval(uploadCleanup)});
  return {server,business,store,coverage,ingress};
}
if(import.meta.url===pathToFileURL(process.argv[1]||'').href){const port=Number(process.env.PORT||19443);if(!Number.isInteger(port)||port<1024||port>65535)throw new Error('端口须为1024–65535');const app=createServer({port});const stopFreeRefresh=app.coverage?.reputation.free.start();app.server.once('close',()=>stopFreeRefresh?.());app.server.listen(port,'127.0.0.1',()=>{console.log(`澄路${app.authority?'官网授权网关':'本机测试环境'}：http://127.0.0.1:${port}`);if(!app.authority)console.log(`首次管理员凭据保存在数据目录的“首次管理员登录.txt”，未输出到日志。`)});for(const signal of ['SIGINT','SIGTERM'])process.on(signal,()=>app.server.close(async()=>{await app.ingress?.stop();app.store.close();process.exit(0)}));}
