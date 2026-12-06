import {networkPolicy,managedNetworkStatus,managedExitDeliverable} from './managed-network.mjs';
import {defaultHelp,legacyClaudeLoginHelp} from './default-help.mjs';
import {validateAttachment} from './attachment-validation.mjs';
import {randomBytes,randomUUID,scryptSync,timingSafeEqual,createHmac} from 'node:crypto';
import {existsSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {hash} from './store.mjs';
import {ManagedExits} from './managed-exits.mjs';
import {Commerce} from './commerce.mjs';
import {AfterSales} from './after-sales.mjs';
import {decodeBase32} from './totp.mjs';
export class Fault extends Error{constructor(status,message){super(message);this.status=status}}
const need=(value,message,status=400)=>{if(!value)throw new Fault(status,message)};
const text=(value,name,max=500)=>{need(typeof value==='string'&&value.trim().length>0&&value.length<=max,`${name}不正确`);return value.trim()};
const integer=(value,name,min=0,max=100000000)=>{need(Number.isSafeInteger(value)&&value>=min&&value<=max,`${name}不正确`);return value};
const id=()=>randomUUID();const token=()=>randomBytes(32).toString('base64url');const day=86400000;
const passwordHash=password=>{const salt=randomBytes(16).toString('hex');return `${salt}:${scryptSync(password,salt,64).toString('hex')}`};
const passwordOK=(password,stored)=>{try{const [salt,expected]=stored.split(':');return timingSafeEqual(scryptSync(password,salt,64),Buffer.from(expected,'hex'))}catch{return false}};
const publicUser=u=>({id:u.id,email:u.email,role:u.role,contact:u.contact,created:u.created,disabled:!!u.disabled});
export class Business {
  constructor(store,{clock=Date.now}={}){this.s=store;this.now=clock;this.agreement='2026-12-03-v1';this.failures=new Map();this.mode='local-sandbox';this.seed();this.migrateNativeLoginHelp();this.managedExits=new ManagedExits(this);this.commerce=new Commerce(this);this.afterSales=new AfterSales(this);this.migrateMachineBindings()}
  seed(){
    const s=this.s;
    for(const p of [['personal','自带出口客户端',9900,0,1,1,0],['bundle','客户端与测试账号套餐',19900,30,2,1,1],['annual','年度测试套餐',99900,365,3,1,1]])s.run('INSERT OR IGNORE INTO plans(id,name,price,days,tier,devices,account) VALUES(?,?,?,?,?,?,?)',...p);
    s.run('INSERT OR IGNORE INTO plans(id,name,price,days,tier,devices,account,active) VALUES(?,?,?,?,?,?,?,?)','trial','7天本机试用',0,7,0,1,0,0);
    if(!s.get("SELECT id FROM users WHERE role='admin'")){
      const password=token();const admin=this.createUser({email:'admin@chenglu.local',password},'admin');
      const file=join(s.folder,'首次管理员登录.txt');writeFileSync(file,`澄路本机测试环境\n账户：admin@chenglu.local\n密码：${password}\n请登录后修改密码。仅保存在这台电脑，切勿对外发布。\n`,{mode:0o600});s.audit(admin.id,'bootstrap',admin.id);
    }
    if(!s.records('faq').length)for(const [title,body] of [['测试支付会扣钱吗？','不会。本机测试支付只改变测试账本，不产生真实资金。'],['关闭窗口与彻底退出有什么区别？','关闭窗口保留系统后台防护；彻底退出会恢复网络设置并停止当前防护。'],['线路全部不可用怎么办？','完整防护模式保持阻断，只重试当前出口。可以手动选择另一出口或通过恢复工具恢复普通联网。'],['测试账号可以登录 Claude 吗？','不能。测试库存用于验证分配、查看、换号和退款流程；真实服务与账号需要另行提供。']])s.record('faq',id(),null,{title,body,version:1,published:true});
    if(!s.get("SELECT value FROM meta WHERE key='help_seed_delivery_v1'")){s.transaction(()=>{let added=0;const existing=s.records('faq');for(const [title,body] of defaultHelp){if(existing.some(r=>r.data.title===title)||existing.length+added>=100)continue;s.record('faq',id(),null,{title,body,version:1,published:true});added++}s.run('INSERT OR REPLACE INTO meta VALUES(?,?)','help_seed_delivery_v1','1');if(added)s.run('INSERT OR REPLACE INTO meta VALUES(?,?)','help_revision',String(this.helpRevision()+1))})}
  }
  migrateNativeLoginHelp(){
    const s=this.s;if(s.get("SELECT value FROM meta WHERE key='help_native_login_v2'"))return;
    s.transaction(()=>{
      const [title,body]=defaultHelp.find(([title])=>title==='怎样从澄路登录 Claude？');let changed=false;
      for(const row of s.records('faq'))if(row.data.title===title&&row.data.body===legacyClaudeLoginHelp&&row.data.version===1){s.record('faq',row.id,row.owner,{...row.data,body,version:2});changed=true}
      if(changed)s.run('INSERT OR REPLACE INTO meta VALUES(?,?)','help_revision',String(this.helpRevision()+1));
      s.run('INSERT OR REPLACE INTO meta VALUES(?,?)','help_native_login_v2','1');
    });
  }
  migrateMachineBindings(){
    // Preserve unambiguous pre-policy installations before any renewal/upgrade
    // moves their device rows. Ambiguous legacy licenses require operator review.
    for(const l of this.s.all('SELECT DISTINCT l.* FROM licenses l JOIN devices d ON d.license_id=l.id')){
      if(this.s.recordByID('license-machine',l.id))continue;
      const rows=this.s.all('SELECT * FROM devices WHERE license_id=? ORDER BY revoked,last_seen DESC,id',l.id),active=rows.filter(d=>!d.revoked),candidates=active.length?active:rows;
      if(new Set(candidates.map(d=>d.installation)).size===1){const d=candidates[0];this.s.record('license-machine',l.id,l.user_id,{installation:d.installation,platform:d.platform,boundAt:d.last_seen,migrated:true})}
    }
  }
  machinePredecessor(licenseId){
    const renewal=this.s.recordByID('renewal',licenseId+':renewal')?.data.fromLicenseId;
    const order=this.s.get('SELECT order_id FROM licenses WHERE id=?',licenseId)?.order_id;
    return renewal||this.s.recordByID('upgrade-order',order+':upgrade')?.data.sourceLicenseId;
  }
  machineBinding(licenseId,seen=new Set()){
    need(!seen.has(licenseId)&&seen.size<256,'授权接续记录存在冲突，请联系客服',409);seen.add(licenseId);
    let binding=this.s.recordByID('license-machine',licenseId);
    const predecessor=this.machinePredecessor(licenseId),ancestor=!binding&&predecessor?this.machineBinding(predecessor,seen):null;
    if(ancestor){const l=this.s.get('SELECT user_id FROM licenses WHERE id=?',licenseId);this.s.record('license-machine',licenseId,l.user_id,{...ancestor.data,inheritedFrom:predecessor});binding=this.s.recordByID('license-machine',licenseId)}
    const devices=this.s.all('SELECT * FROM devices WHERE license_id=? ORDER BY revoked,last_seen DESC,id',licenseId),active=devices.filter(d=>!d.revoked);
    need(active.length<=1,'旧授权存在多台活动设备，请联系客服核定唯一电脑',409);
    if(!binding&&devices.length){const candidates=active.length?active:devices;need(new Set(candidates.map(d=>d.installation)).size===1,'旧授权设备记录存在冲突，请联系客服处理',409);const d=candidates[0];this.s.record('license-machine',licenseId,d.user_id,{installation:d.installation,platform:d.platform,boundAt:d.last_seen,migrated:true});binding=this.s.recordByID('license-machine',licenseId)}
    return binding;
  }
  createUser(input,role='user'){
    const email=text(input.email,'邮箱',254).toLowerCase(),password=text(input.password,'密码',128);need(/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email),'邮箱格式不正确');need(password.length>=12,'密码至少12位');need(!this.s.get('SELECT id FROM users WHERE email=?',email),'该邮箱已注册',409);
    const uid=id();this.s.run('INSERT INTO users(id,email,password,role,created) VALUES(?,?,?,?,?)',uid,email,passwordHash(password),role,this.now());return publicUser(this.s.get('SELECT * FROM users WHERE id=?',uid));
  }
  login(input){
    const email=text(input.email,'邮箱',254).toLowerCase(),password=text(input.password,'密码',128),now=this.now();const rate=this.failures.get(email)||{count:0,start:now};if(now-rate.start>15*60000){rate.count=0;rate.start=now}need(rate.count<8,'尝试次数过多，请15分钟后重试',429);
    const u=this.s.get('SELECT * FROM users WHERE email=?',email);
    if(!u||u.disabled||!passwordOK(password,u.password)){rate.count++;this.failures.set(email,rate);throw new Fault(401,'账户或密码不正确')}
    this.failures.delete(email);const value=token();this.s.run('INSERT INTO sessions VALUES(?,?,?)',hash(value),u.id,now+day);this.s.audit(u.id,'login',u.id);return {token:value,user:publicUser(u),mode:this.mode};
  }
  auth(value){need(typeof value==='string'&&value.length<200,'请登录',401);const u=this.s.get('SELECT u.* FROM users u JOIN sessions s ON s.user_id=u.id WHERE s.token=? AND s.expires>? AND u.disabled=0',hash(value),this.now());need(u,'登录已失效',401);return u}
  admin(u){need(u.role==='admin','需要管理员权限',403)}
  owner(u,record){need(record,'记录不存在',404);need(record.user_id===u.id||record.owner===u.id,'无权访问此记录',403);return record}
  logout(value){this.s.run('DELETE FROM sessions WHERE token=?',hash(value));return {ok:true}}
  reauthenticate(u,password){
    const key='reveal:'+u.id,now=this.now();let rate=this.failures.get(key);
    if(!rate||now-rate.start>=15*60000||now<rate.start)rate={count:0,start:now};
    need(rate.count<8,'身份确认次数过多，请15分钟后重试',429);
    const current=this.s.get('SELECT * FROM users WHERE id=?',u.id);
    if(!current||current.disabled||typeof password!=='string'||password.length>128||!passwordOK(password,current.password)){rate.count++;this.failures.set(key,rate);throw new Fault(403,'当前账户密码不正确')}
    this.failures.delete(key);
  }
  changePassword(u,input){need(passwordOK(text(input.current,'原密码',128),u.password),'原密码不正确',403);const p=text(input.password,'新密码',128);need(p.length>=12,'密码至少12位');this.s.transaction(()=>{this.s.run('UPDATE users SET password=? WHERE id=?',passwordHash(p),u.id);this.s.run('DELETE FROM sessions WHERE user_id=?',u.id);this.s.audit(u.id,'password.change',u.id)});return {ok:true,requiresLogin:true}}
  accept(u,input){need(input.version===this.agreement&&input.accepted===true,'需要明确同意当前协议');this.s.run('INSERT OR REPLACE INTO agreements VALUES(?,?,?)',u.id,this.agreement,this.now());return {version:this.agreement,accepted:true}}
  requireAgreement(u){need(this.s.get('SELECT * FROM agreements WHERE user_id=? AND version=?',u.id,this.agreement),'请先阅读并同意当前协议',409)}
  balance(uid){return Number(this.s.get('SELECT COALESCE(SUM(delta),0) AS value FROM ledger WHERE user_id=?',uid).value)}
  licenseActive(l){return !!l&&l.state==='active'&&l.starts<=this.now()&&(l.expires===null||l.expires>this.now())}
  plans(activeOnly=false){return this.s.all('SELECT * FROM plans'+(activeOnly?' WHERE active=1':'')).map(p=>this.planTerms(p))}
  planTerms(p){const policy=this.s.recordByID('plan-usage',p.id+':usage')?.data;return {...p,managedNetworkPolicy:networkPolicy(policy?.managedNetworkPolicy),trafficLimitBytes:policy?.limitBytes??null,managedExitSlots:policy?.managedExitSlots??(p.account?1:0),refundPolicy:policy?.refundPolicy??(p.days?'remaining_days':'full')}}
  usageForLicense(lid,period=new Date(this.now()).toISOString().slice(0,7)){const r=this.s.recordByID('usage',lid+':usage:'+period);return {period,upload:r?.data.upload||0,download:r?.data.download||0,limitBytes:this.s.recordByID('license-terms',lid+':terms')?.data.trafficLimitBytes??null}}
  usage(u){const rows=this.s.all('SELECT * FROM licenses WHERE user_id=?',u.id).map(l=>({licenseId:l.id,...this.usageForLicense(l.id)}));return {period:new Date(this.now()).toISOString().slice(0,7),upload:rows.reduce((a,r)=>a+r.upload,0),download:rows.reduce((a,r)=>a+r.download,0),licenses:rows,days:this.s.records('usage-day',u.id).map(r=>r.data).sort((a,b)=>b.day.localeCompare(a.day)||a.licenseId.localeCompare(b.licenseId)).slice(0,100),source:'device-reported',testOnly:true}}
  reportUsage(secret,input){
    if(input.day!==undefined)return this.reportDatedUsage(secret,input);
    const {device,license}=this.deviceAuth(secret),session=text(input.sessionId,'计量会话',100);
    need(/^[A-Za-z0-9-]+$/.test(session),'计量会话不正确');
    const upload=integer(input.upload,'上行字节',0,1000000000000000),download=integer(input.download,'下行字节',0,1000000000000000);
    return this.s.transaction(()=>{
      const key=device.id+':meter:'+session,prior=this.s.recordByID('usage-cursor',key)?.data;
      const receipt=()=>this.s.signed({schema:1,topic:'usage-receipt',deviceId:device.id,sessionId:session,upload,download});
      if(prior&&(upload<prior.upload||download<prior.download))return {...this.usageForLicense(license.id),ignored:true,receipt:receipt()};
      const up=upload-(prior?.upload||0),down=download-(prior?.download||0),usage=this.usageForLicense(license.id);
      need(Number.isSafeInteger(usage.upload+up)&&Number.isSafeInteger(usage.download+down),'累计流量超出范围');
      this.s.record('usage-cursor',key,device.user_id,{upload,download});
      this.s.record('usage',license.id+':usage:'+usage.period,device.user_id,{upload:usage.upload+up,download:usage.download+down});
      this.s.run('UPDATE devices SET last_seen=? WHERE id=?',this.now(),device.id);
      return {...usage,upload:usage.upload+up,download:usage.download+down,testOnly:true,receipt:receipt()};
    });
  }
  reportDatedUsage(secret,input){
    const {device}=this.deviceAuth(secret,{requireActive:false}),session=text(input.sessionId,'计量会话',100),day=text(input.day,'计量日期',10),licenseId=text(input.licenseId,'计量授权',80);
    need(/^[A-Za-z0-9-]+$/.test(session)&&/^\d{4}-\d{2}-\d{2}$/.test(day),'计量会话或日期不正确');
    const measured=Date.parse(day+'T00:00:00.000Z'),today=new Date(this.now()).toISOString().slice(0,10);
    need(Number.isFinite(measured)&&new Date(measured).toISOString().slice(0,10)===day&&day<=today&&measured>=this.now()-401*86400000,'计量日期超出可补报范围');
    const license=this.s.get('SELECT * FROM licenses WHERE id=?',licenseId);need(license&&license.user_id===device.user_id,'计量授权不属于当前账户',403);
    need(license.starts<measured+86400000&&(license.expires===null||license.expires>=measured),'计量日期不在授权生效区间');
    const upload=integer(input.upload,'上行字节',0,1000000000000000),download=integer(input.download,'下行字节',0,1000000000000000),period=day.slice(0,7);
    return this.s.transaction(()=>{
      const key=device.id+':dated-meter:'+session+':'+licenseId+':'+day,prior=this.s.recordByID('usage-cursor',key)?.data;
      need(!prior||(upload>=prior.upload&&download>=prior.download),'流量累计值已回退，原账本保留',409);
      const up=upload-(prior?.upload||0),down=download-(prior?.download||0),month=this.usageForLicense(licenseId,period),dailyKey=licenseId+':day:'+day,daily=this.s.recordByID('usage-day',dailyKey)?.data||{upload:0,download:0};
      need([month.upload+up,month.download+down,daily.upload+up,daily.download+down].every(Number.isSafeInteger),'累计流量超出范围');
      this.s.record('usage-cursor',key,device.user_id,{upload,download,licenseId,day});
      this.s.record('usage',licenseId+':usage:'+period,device.user_id,{upload:month.upload+up,download:month.download+down});
      this.s.record('usage-day',dailyKey,device.user_id,{licenseId,day,upload:daily.upload+up,download:daily.download+down});
      this.s.run('UPDATE devices SET last_seen=? WHERE id=?',this.now(),device.id);
      return {...month,upload:month.upload+up,download:month.download+down,testOnly:true,receipt:this.s.signed({schema:1,topic:'usage-receipt',deviceId:device.id,sessionId:session,licenseId,day,upload,download})};
    });
  }
  safeOrder(o){const q=this.s.recordByID('upgrade-order',o.id+':upgrade')?.data;return {...o,...(q?{upgrade:{credit:q.credit,expiresAt:q.expiresAt,sourceLicenseId:q.sourceLicenseId,preserveSource:q.preserveSource}}:{})}}
  safeLicense(l){const {code_secret,code_hash,...rest}=l;return {...rest,effective:this.licenseActive(l),renewalFrom:this.s.recordByID('renewal',l.id+':renewal')?.data.fromLicenseId||null,testOnly:true}}
  me(u){this.reconcileRenewals(u.id);return {refunds:this.s.records('refund',u.id).map(r=>({id:r.id,...r.data})),usage:this.usage(u),user:publicUser(u),mode:this.mode,balance:this.balance(u.id),agreementVersion:this.agreement,accepted:!!this.s.get('SELECT 1 FROM agreements WHERE user_id=? AND version=?',u.id,this.agreement),licenses:this.s.all('SELECT * FROM licenses WHERE user_id=? ORDER BY starts DESC',u.id).map(l=>this.safeLicense(l)),devices:this.s.all('SELECT id,name,platform,license_id,revoked,last_seen,config_version FROM devices WHERE user_id=?',u.id),orders:this.s.all('SELECT * FROM orders WHERE user_id=? ORDER BY created DESC',u.id).map(o=>this.safeOrder(o)),ledger:this.s.all('SELECT * FROM ledger WHERE user_id=? ORDER BY created DESC',u.id)}}
  contact(u,input){const value=text(input.contact,'联系方式',200);this.s.run('UPDATE users SET contact=? WHERE id=?',value,u.id);return {contact:value}}
  createOrder(u,input){
    this.requireAgreement(u);const key=text(input.requestKey,'请求编号',100),kind=input.kind||'purchase';need(['purchase','recharge'].includes(kind),'订单类型不正确');const existing=this.s.get('SELECT * FROM orders WHERE user_id=? AND request_key=?',u.id,key);
    if(existing){need(existing.kind===kind&&(kind==='purchase'?existing.plan_id===input.planId:existing.amount===integer(input.amount,'充值金额（分）',100,10000000)),'同一请求编号对应了不同订单',409);return existing}
    let plan=null,amount;
    if(kind==='purchase'){need(!this.commerce.pendingUpgrades(u.id).some(r=>[r.data.sourcePlanId,r.data.target.id].includes(input.planId)),'请先完成或取消对应的升级订单',409);plan=this.s.get('SELECT * FROM plans WHERE id=? AND active=1',text(input.planId,'套餐',80));need(plan,'套餐不可用',404);plan=this.planTerms(plan);amount=plan.price}else amount=integer(input.amount,'充值金额（分）',100,10000000);
    return this.s.transaction(()=>{const oid=id();this.s.run('INSERT INTO orders(id,user_id,kind,plan_id,amount,state,request_key,created) VALUES(?,?,?,?,?,?,?,?)',oid,u.id,kind,plan?.id??null,amount,'pending',key,this.now());if(plan)this.s.record('order-terms',oid+':terms',u.id,{...plan});this.s.audit(u.id,'order.create',oid,{kind,amount});return this.s.get('SELECT * FROM orders WHERE id=?',oid)});
  }
  issueLicense(uid,plan,orderId=null,trial=false,options={}){
    const code='TEST-'+randomBytes(20).toString('hex').toUpperCase(),lid=id();
    const prior=(trial||options.startNow)?null:this.s.get("SELECT * FROM licenses WHERE user_id=? AND plan_id=? AND state='active' AND expires>? ORDER BY expires DESC LIMIT 1",uid,plan.id,this.now());
    const starts=trial?this.now():Math.max(this.now(),prior?.expires||0),expires=plan.days?starts+plan.days*day:null;
    this.s.run('INSERT INTO licenses VALUES(?,?,?,?,?,?,?,?,?,?)',lid,uid,orderId,plan.id,hash(code),this.s.encrypt(code),'active',starts,expires,trial?1:0);
    this.s.record('license-terms',lid+':terms',uid,{...plan});
    if(prior)this.s.record('renewal',lid+':renewal',uid,{fromLicenseId:prior.id,toLicenseId:lid,starts});
    const predecessor=prior?.id||this.s.recordByID('upgrade-order',orderId+':upgrade')?.data.sourceLicenseId;
    const machine=predecessor?this.machineBinding(predecessor):null;
    if(machine)this.s.record('license-machine',lid,uid,{...machine.data,inheritedFrom:predecessor});
    // Legacy fixtures auto-fill only the legacy test pool. Claude email/session
    // inventory always waits for an explicit operator assignment after purchase.
    if(plan.account&&!prior&&!options.deferAccount){const stock=this.s.get("SELECT id FROM inventory WHERE state='available' AND kind='test-account' ORDER BY created LIMIT 1");if(stock)this.s.run("UPDATE inventory SET state='assigned',license_id=?,user_id=? WHERE id=?",lid,uid,stock.id)}
    this.s.bump();this.notice(uid,'授权已发放',trial?'7天本机试用已开通。':'测试订单已结算，可在个人中心查看测试授权。');return lid;
  }
  reconcileRenewals(uid){
    // A renewal follows only its recorded predecessor; a refund/revocation never
    // resurrects devices or accounts. Rotate the binding, not its bearer secret.
    return this.s.transaction(()=>{
      const links=this.s.records('renewal',uid).sort((a,b)=>a.data.starts-b.data.starts);
      for(const r of links){
        if(r.data.starts>this.now())continue;
        const previous=this.s.get('SELECT * FROM licenses WHERE id=?',r.data.fromLicenseId),next=this.s.get('SELECT * FROM licenses WHERE id=?',r.data.toLicenseId);
        if(!previous||!next||previous.state!=='active'||next.state!=='active'||previous.user_id!==uid||next.user_id!==uid||previous.expires!==next.starts)continue;
        const terms=this.s.recordByID('license-terms',next.id+':terms')?.data;
        if(!terms)continue;
        const previousMachine=this.machineBinding(previous.id),nextMachine=this.machineBinding(next.id);
        if(previousMachine&&nextMachine&&previousMachine.data.installation!==nextMachine.data.installation)continue;
        if(previousMachine&&!nextMachine)this.s.record('license-machine',next.id,uid,{...previousMachine.data,inheritedFrom:previous.id});
        let available=1-this.s.get('SELECT COUNT(*) AS n FROM devices WHERE license_id=? AND revoked=0',next.id).n,changed=false;
        for(const device of this.s.all('SELECT id FROM devices WHERE license_id=? AND revoked=0 ORDER BY id',previous.id)){
          if(available<=0)break;
          this.s.run('UPDATE devices SET license_id=? WHERE id=?',next.id,device.id);available--;changed=true;
          this.s.audit(uid,'device.renew',device.id,{from:previous.id,to:next.id});
        }
        if(terms.account&&!this.s.get("SELECT id FROM inventory WHERE license_id=? AND state='assigned'",next.id)){
          const account=this.s.get("SELECT id FROM inventory WHERE license_id=? AND state='assigned' AND user_id=? ORDER BY id LIMIT 1",previous.id,uid);
          if(account){this.s.run('UPDATE inventory SET license_id=? WHERE id=?',next.id,account.id);changed=true;this.s.audit(uid,'inventory.renew',account.id,{from:previous.id,to:next.id})}
        }
        changed=this.managedExits.renew(uid,previous,next,terms)||changed;
        if(changed){this.s.bump();this.notice(uid,'续费权益已接续','原设备凭据、测试账号与已分配出口按名额接续到下一段授权。超出新套餐名额的权益不自动接续。')}
      }
    });
  }
  settle(order,source){
    need(order.state==='pending'||order.state==='offline-review','该订单不可付款',409);this.s.run("UPDATE orders SET state='paid',paid=? WHERE id=?",this.now(),order.id);
    if(order.kind==='recharge')this.s.run('INSERT INTO ledger VALUES(?,?,?,?,?,?)',id(),order.user_id,order.id,order.amount,'recharge',this.now());
    else if(order.kind==='upgrade')this.commerce.settleUpgrade(order);
    else this.issueLicense(order.user_id,(this.s.recordByID('order-terms',order.id+':terms')?.data||this.s.get('SELECT * FROM plans WHERE id=?',order.plan_id)),order.id);
    this.s.audit(order.user_id,'order.settle',order.id,{source,amount:order.amount,testOnly:true});
  }
  signedPayment(event){const body=JSON.stringify(event),timestamp=String(this.now());const signature=createHmac('sha256',this.s.keys.payments).update(timestamp+'.'+body).digest('hex');return {body,timestamp,signature}}
  paymentCallback(body,timestamp,signature){
    need(typeof body==='string'&&body.length<10000,'回调过大');need(/^\d{13}$/.test(String(timestamp))&&Math.abs(this.now()-Number(timestamp))<=300000,'支付回调已过期',401);
    const expected=createHmac('sha256',this.s.keys.payments).update(timestamp+'.'+body).digest('hex');need(typeof signature==='string'&&/^[0-9a-f]{64}$/.test(signature)&&timingSafeEqual(Buffer.from(expected,'hex'),Buffer.from(signature,'hex')),'支付回调签名不正确',401);
    let event;try{event=JSON.parse(body)}catch{throw new Fault(400,'支付回调格式不正确')}
    text(event.id,'事件编号',100);const digest=hash(body);
    return this.s.transaction(()=>{
      const prior=this.s.get('SELECT * FROM payment_events WHERE id=?',event.id);if(prior){need(prior.digest===digest,'回调编号冲突',409);return {duplicate:true,orderId:prior.order_id,testOnly:true}}
      const o=this.s.get('SELECT * FROM orders WHERE id=?',event.orderId);need(o,'订单不存在',404);need(event.amount===o.amount&&event.currency===o.currency&&event.status==='paid','回调金额、币种或状态不匹配');
      need(o.state==='pending'||o.state==='paid','订单状态不接受支付回调',409);
      if(o.state==='pending')this.settle(o,'sandbox-callback');
      this.s.run('INSERT INTO payment_events VALUES(?,?,?,?)',event.id,o.id,digest,this.now());return {orderId:o.id,state:'paid',testOnly:true,duplicate:o.state==='paid'};
    });
  }
  sandboxPay(u,input){const o=this.owner(u,this.s.get('SELECT * FROM orders WHERE id=?',text(input.orderId,'订单',80)));need(input.confirmTest===true,'请确认这只是测试付款');const signed=this.signedPayment({id:'sandbox-'+o.id,orderId:o.id,amount:o.amount,currency:'CNY',status:'paid'});return this.paymentCallback(signed.body,signed.timestamp,signed.signature)}
  walletPay(u,input){return this.s.transaction(()=>{const o=this.owner(u,this.s.get('SELECT * FROM orders WHERE id=?',text(input.orderId,'订单',80)));if(o.state==='paid'){need(this.s.get("SELECT id FROM ledger WHERE order_id=? AND kind='purchase'",o.id),'该订单不是余额支付',409);return {orderId:o.id,state:'paid',duplicate:true}}
    need(['purchase','upgrade'].includes(o.kind),'充值不能使用余额支付');need(o.state==='pending','订单状态不允许余额支付',409);need(this.balance(u.id)>=o.amount,'测试余额不足',409);this.s.run('INSERT INTO ledger VALUES(?,?,?,?,?,?)',id(),u.id,o.id,-o.amount,'purchase',this.now());this.settle(o,'wallet');return {orderId:o.id,state:'paid',testOnly:true}})}
  cancelOrder(u,oid){const o=this.owner(u,this.s.get('SELECT * FROM orders WHERE id=?',oid));need(o.state==='pending'||o.state==='offline-review','仅待付款订单可取消',409);this.s.transaction(()=>{this.s.run("UPDATE orders SET state='cancelled' WHERE id=?",oid);const offline=this.s.recordByID('offline',oid);if(offline)this.s.record('offline',oid,u.id,{...offline.data,state:'cancelled'});this.s.audit(u.id,'order.cancel',oid)});return {ok:true}}
  offlineRequest(u,input){const o=this.owner(u,this.s.get('SELECT * FROM orders WHERE id=?',text(input.orderId,'订单',80)));need(o.state==='pending','订单不可申请线下付款',409);this.s.transaction(()=>{this.s.record('offline',o.id,u.id,{note:text(input.note,'说明',2000),state:'pending',testOnly:true});this.s.run("UPDATE orders SET state='offline-review' WHERE id=?",o.id)});return {state:'pending',testOnly:true}}
  reviewOffline(admin,input){this.admin(admin);return this.s.transaction(()=>{const o=this.s.get('SELECT * FROM orders WHERE id=?',text(input.orderId,'订单',80));need(o&&o.state==='offline-review','没有待审核付款',409);const r=this.s.recordByID('offline',o.id);need(typeof input.approve==='boolean','缺少审核结果');if(input.approve)this.settle(o,'sandbox-offline-review');else this.s.run("UPDATE orders SET state='pending' WHERE id=?",o.id);this.s.record('offline',o.id,o.user_id,{...r.data,state:input.approve?'approved':'rejected',reviewer:admin.id,reason:text(input.reason,'审核说明',1000)});this.s.audit(admin.id,'offline.review',o.id,{approve:input.approve});return {state:input.approve?'paid':'pending'}})}
  requestRefund(u,input){return this.commerce.requestRefund(u,input)}
  reviewRefund(admin,input){return this.commerce.reviewRefund(admin,input)}
  trial(u){this.requireAgreement(u);return this.s.transaction(()=>{need(!this.s.get('SELECT id FROM licenses WHERE user_id=? AND trial=1',u.id),'每个账户仅可试用一次',409);return {id:this.issueLicense(u.id,this.s.get('SELECT * FROM plans WHERE id=?','trial'),null,true),testOnly:true}})}
  revealCode(u,lid){const l=this.owner(u,this.s.get('SELECT * FROM licenses WHERE id=?',lid));need(l.state==='active','授权已撤销',409);this.s.audit(u.id,'license.reveal',lid);return {code:this.s.decrypt(l.code_secret),testOnly:true}}
  activate(u,input,{codeOnly=false}={}){if(!codeOnly)this.requireAgreement(u);return this.s.transaction(()=>{const code=text(input.code,'授权码',100),l=this.s.get('SELECT * FROM licenses WHERE code_hash=?',hash(code));need(l&&l.user_id===u.id,'授权码不属于当前账户',403);need(this.licenseActive(l),'授权尚未生效、已到期或撤销',409);const installation=text(input.installation,'安装标识',100),name=text(input.name,'设备名称',100);need(['macos','windows'].includes(input.platform),'平台不正确');const plan=this.s.recordByID('license-terms',l.id+':terms')?.data||this.s.get('SELECT * FROM plans WHERE id=?',l.plan_id),existing=this.s.get('SELECT * FROM devices WHERE user_id=? AND installation=?',u.id,installation);
    if(existing&&existing.license_id!==l.id)this.machineBinding(existing.license_id);
    const binding=this.machineBinding(l.id);need(!binding||binding.data.installation===installation,'此授权已绑定另一台电脑；换机需客服处理',409);
    const count=this.s.get('SELECT COUNT(*) AS n FROM devices WHERE license_id=? AND revoked=0 AND id!=?',l.id,existing?.id??'').n;need(count<1,'授权设备数量已用完，请先解绑旧设备',409);const did=existing?.id??id(),secret=token();
    if(existing){need(this.s.records('device-restoration',u.id).filter(r=>r.data.deviceId===existing.id&&r.data.at>this.now()-30*day).length<3,'30天内最多自助恢复3次，请联系客服',429);this.s.record('device-restoration',id(),u.id,{deviceId:existing.id,at:this.now()})}
    if(!binding){
      const data={installation,platform:input.platform,boundAt:this.now()};this.s.record('license-machine',l.id,u.id,data);
      // First activation can occur after buying a renewal/upgrade. Reserve its
      // unbound predecessors too, including retained perpetual software rights.
      let source=this.machinePredecessor(l.id);const seen=new Set([l.id]);
      while(source&&!seen.has(source)){seen.add(source);if(this.machineBinding(source))break;this.s.record('license-machine',source,u.id,{...data,establishedBy:l.id});source=this.machinePredecessor(source)}
    }
    this.s.run('INSERT INTO devices(id,user_id,license_id,installation,name,platform,token_hash,revoked,last_seen) VALUES(?,?,?,?,?,?,?,0,?) ON CONFLICT(id) DO UPDATE SET license_id=excluded.license_id,name=excluded.name,platform=excluded.platform,token_hash=excluded.token_hash,revoked=0,last_seen=excluded.last_seen',did,u.id,l.id,installation,name,input.platform,hash(secret),this.now());this.s.audit(u.id,'device.activate',did);this.s.bump();return {deviceId:did,deviceToken:secret,license:this.safeLicense(l),testOnly:true};})}
  recoverDevice(u,input){
    this.requireAgreement(u);this.reauthenticate(u,input.password);
    need(input.confirm===true,'请确认旧设备凭据将立即失效');
    const did=text(input.deviceId,'设备',80),action=text(input.action,'操作',20),requestKey=text(input.requestKey,'请求编号',100);
    need(['restore','switch'].includes(action),'设备操作不正确');
    const target=action==='switch'?text(input.licenseId,'目标授权',80):null;
    const fingerprint=hash(JSON.stringify({did,action,target})),key=u.id+':device-change:'+requestKey;
    return this.s.transaction(()=>{
      this.reconcileRenewals(u.id);
      const device=this.owner(u,this.s.get('SELECT * FROM devices WHERE id=?',did));
      need(!device.installation.startsWith('mac-')||input.installation===device.installation,'只能在原电脑自助恢复；换电脑请提交工单',409);
      const binding=this.machineBinding(device.license_id);need(!binding||binding.data.installation===device.installation,'原设备绑定已撤销，请联系客服处理',409);
      const prior=this.s.recordByID('device-change',key);
      if(prior){
        need(prior.owner===u.id&&prior.data.fingerprint===fingerprint,'同一请求编号对应了不同操作',409);
        need(this.now()>=prior.data.createdAt&&this.now()<prior.data.expiresAt,'恢复结果已过期，请关闭后重新发起恢复',409);
        const result=this.s.decrypt(prior.data.secret);
        need(device.revoked===0&&device.token_hash===hash(result.deviceToken)&&device.license_id===result.license.id&&this.licenseActive(this.s.get('SELECT * FROM licenses WHERE id=?',device.license_id)),'该恢复结果已被后续变更撤销，请重新操作',409);
        return {...result,replayed:true};
      }
      const license=this.owner(u,this.s.get('SELECT * FROM licenses WHERE id=?',target??device.license_id));
      need(this.s.records('device-change',u.id).filter(r=>r.data.deviceId===did&&r.data.createdAt>this.now()-30*day).length<3,'30天内最多自助恢复或换码3次，请联系客服',429);
      const result=this.activate(u,{code:this.s.decrypt(license.code_secret),installation:device.installation,name:device.name,platform:device.platform});
      const response={...result,installation:device.installation,platform:device.platform,action};
      this.s.record('device-change',key,u.id,{deviceId:did,fingerprint,createdAt:this.now(),expiresAt:this.now()+5*60000,secret:this.s.encrypt(response)});
      this.s.audit(u.id,'device.'+action,did,{fromLicenseId:device.license_id,toLicenseId:license.id});
      return response;
    });
  }
  transferDevice(admin,input){
    this.admin(admin);this.reauthenticate(admin,input.password);
    const licenseId=text(input.licenseId,'授权',80),installation=text(input.installation,'新电脑安装标识',100),reason=text(input.reason,'换机原因',1000);
    need(/^(mac-[a-f0-9]{64}|[A-Za-z0-9_-]{8,100})$/.test(installation),'安装标识无效');
    return this.s.transaction(()=>{
      const l=this.s.get('SELECT * FROM licenses WHERE id=?',licenseId);need(this.licenseActive(l),'授权无效',409);
      const old=this.s.recordByID('license-machine',licenseId),legacy=this.s.get('SELECT id FROM devices WHERE license_id=?',licenseId);
      need((old||legacy)&&old?.data.installation!==installation,'需要不同于原电脑的新安装标识',409);
      const data={installation,platform:installation.startsWith('mac-')?'macos':'windows',boundAt:this.now(),transferredAt:this.now()};
      this.s.run('UPDATE devices SET revoked=1 WHERE license_id=?',licenseId);this.s.record('license-machine',licenseId,l.user_id,data);
      // A queued renewal belongs to this same license, not another device slot.
      const descendants=new Set([licenseId]);
      for(const r of this.s.records('renewal',l.user_id).sort((a,b)=>a.data.starts-b.data.starts)){
        if(!descendants.has(r.data.fromLicenseId)||r.data.starts<=this.now())continue;
        const next=this.s.get('SELECT * FROM licenses WHERE id=?',r.data.toLicenseId);if(!next||next.state!=='active')continue;
        this.s.record('license-machine',next.id,l.user_id,{...data,inheritedFrom:r.data.fromLicenseId});descendants.add(next.id);
      }
      this.s.audit(admin.id,'device.transfer',licenseId,{reason});this.notice(l.user_id,'换机已批准','旧设备已撤销，请在新电脑使用原授权绑定。旧离线配置最长15分钟失效，已发出的第三方凭据需在官方端另行撤销。');this.s.bump();return {ok:true};
    });
  }

  unbind(u,did){const d=this.owner(u,this.s.get('SELECT * FROM devices WHERE id=?',did));this.s.transaction(()=>{this.s.run('UPDATE devices SET revoked=1 WHERE id=?',d.id);this.s.bump();this.s.audit(u.id,'device.unbind',d.id)});return {ok:true}}
  deviceAuth(secret,{requireActive=true}={}){const d=this.s.get('SELECT d.* FROM devices d JOIN users u ON u.id=d.user_id WHERE d.token_hash=? AND d.revoked=0 AND u.disabled=0',hash(secret||''));need(d,'设备凭据无效',401);this.reconcileRenewals(d.user_id);d.license_id=this.s.get('SELECT license_id FROM devices WHERE id=?',d.id).license_id;const l=this.s.get('SELECT * FROM licenses WHERE id=?',d.license_id);need(l&&l.user_id===d.user_id,'设备授权归属无效',403);const binding=this.machineBinding(l.id);need(binding&&binding.data.installation===d.installation,'当前设备已不属于此授权的绑定电脑',403);if(requireActive)need(this.licenseActive(l),'设备授权未生效、已到期或已撤销',403);return {device:d,license:l}}
  preparation(secret,input){
    need(typeof input.nonce==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(input.nonce),'请求编号不正确');
    const {device,license}=this.deviceAuth(secret);this.managedExits.sweep(device.user_id);
    const terms=this.s.recordByID('license-terms',license.id+':terms')?.data||this.s.get('SELECT * FROM plans WHERE id=?',license.plan_id),accountRequired=terms.account===1;
    const assigned=!!this.s.get("SELECT id FROM inventory WHERE license_id=? AND user_id=? AND state='assigned'",license.id,device.user_id);
    const availableExits=this.s.records('exit',device.user_id).filter(r=>r.data.active&&(r.data.source!=='managed'||(r.data.licenseId===license.id&&managedExitDeliverable(this,r)))).length;
    if(input.installation!==undefined)need(/^mac-[a-f0-9]{64}$/.test(input.installation)&&input.installation===device.installation,'授权已绑定其他电脑，请联系商家核对设备',403);
    const issuedAt=this.now();
    return this.s.signed({schema:1,topic:'device-preparation',mode:this.mode,deviceId:device.id,installation:device.installation,nonce:input.nonce,issuedAt,expiresAt:Math.min(issuedAt+60000,license.expires??Infinity),license:{id:license.id,expiresAt:license.expires},accountRequired,accountAssigned:accountRequired&&assigned,availableExits});
  }
  config(secret){const {device:d,license:l}=this.deviceAuth(secret);this.managedExits.sweep(d.user_id);const revision=this.s.revision(),usage=this.usageForLicense(l.id);need(usage.limitBytes===null||usage.upload+usage.download<usage.limitBytes,'本期测试流量额度已用完，保持阻断直到重置或更换授权',403);this.s.run('UPDATE devices SET last_seen=?,config_version=? WHERE id=?',this.now(),revision,d.id);const exits=this.s.records('exit',d.user_id).filter(r=>r.data.active&&(r.data.source!=='managed'||(r.data.licenseId===l.id&&managedExitDeliverable(this,r)))).map(r=>({id:r.id,name:r.data.name,expectedIPv4:r.data.expectedIPv4,provider:this.s.decrypt(r.data.secret),testOnly:r.data.testOnly,source:r.data.source||'self',network:managedNetworkStatus(this,r)}));return this.s.signed({schema:1,mode:this.mode,deviceId:d.id,licenseId:l.id,revision,issuedAt:this.now(),expiresAt:Math.min(l.expires??Infinity,this.now()+15*60000),policy:{ipv6:'block',failure:'closed',crossExitFailover:false},usage,exits})}
  saveExit(u,input){const name=text(input.name,'出口名称',100);need(input.provider&&Array.isArray(input.provider.proxies)&&input.provider.proxies.length>0&&input.provider.proxies.length<=256,'需要1–256个节点');need(JSON.stringify(input.provider).length<=500000,'配置过大');const expected=input.expectedIPv4||'';need(!expected||/^(?:\d{1,3}\.){3}\d{1,3}$/.test(expected)&&expected.split('.').every(x=>+x<=255),'出口IPv4不正确');const rid=input.id||id();if(input.id){const prior=this.owner(u,this.s.recordByID('exit',rid));need(prior.data.source!=='managed','管理员分配的出口不能自行修改',403)}else need(this.s.records('exit',u.id).filter(r=>r.data.active).length<5,'最多5个出口',409);
    this.s.transaction(()=>{this.s.record('exit',rid,u.id,{name,expectedIPv4:expected,secret:this.s.encrypt(input.provider),active:true,testOnly:input.testOnly!==false});this.s.bump();this.s.audit(u.id,'exit.save',rid)});return {id:rid,name,expectedIPv4:expected};}
  listExits(u){this.reconcileRenewals(u.id);this.managedExits.sweep(u.id);return this.s.records('exit',u.id).map(r=>({id:r.id,name:r.data.name,expectedIPv4:r.data.expectedIPv4,active:r.data.active,testOnly:r.data.testOnly,updated:r.updated,source:r.data.source||'self',licenseId:r.data.licenseId||null,network:managedNetworkStatus(this,r)}))}
  deleteExit(u,rid){const exit=this.owner(u,this.s.recordByID('exit',rid));need(exit.data.source!=='managed','管理员分配的出口需由管理员撤销',403);this.s.transaction(()=>{this.s.run("DELETE FROM records WHERE kind='exit' AND id=?",rid);this.s.bump();this.s.audit(u.id,'exit.delete',rid)});return {ok:true}}
  notice(uid,title,body,kind='account'){return this.s.record('notice',id(),uid,{title,body,kind,read:false,testOnly:true})}
  messages(u){return [...this.s.records('notice',u.id),...this.s.records('announcement').filter(r=>r.data.published)].map(r=>({id:r.id,...r.data,created:r.created,read:r.data.read||!!this.s.recordByID('read',u.id+':'+r.id)}))}
  readMessage(u,rid){const r=this.s.recordByID('notice',rid)||this.s.recordByID('announcement',rid);need(r&&(r.owner===null||r.owner===u.id),'消息不存在',404);this.s.record('read',u.id+':'+rid,u.id,{read:true});return {ok:true}}
  inventory(admin,input){this.admin(admin);const iid=id();need(input.testOnly===true,'请确认当前是本机业务验证环境');
    if(input.kind==='claude-session'){
      const email=text(input.email,'注册邮箱',200).toLowerCase(),automatic=input.loginMode==='gmail_automatic';
      need(input.loginMode===undefined||['magic_link','gmail_automatic'].includes(input.loginMode),'登录方式不支持');
      const sessionKey=automatic?'':text(input.sessionKey,'Session Key',8192);
      need(!automatic||(!input.sessionKey&&!input.inviteEnabled),'自动邮件登录不接收会话密钥或团队邀请');
      need(input.inviteEnabled===undefined||typeof input.inviteEnabled==='boolean','团队邀请标记必须为布尔值');
      need(/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)&&!/[\r\n\x00-\x20]/.test(sessionKey)&&(automatic||sessionKey.length>=20),'注册邮箱或 Session Key 格式不正确');
      need(!['password','auxPassword','totpSecret','loginURL','inviteURL'].some(k=>input[k]),'Claude 交付仅保存注册邮箱和 Session Key，邮件登录链接请单独交付');
      this.s.run('INSERT INTO inventory VALUES(?,?,?,?,?,?,?,?)',iid,text(input.label,'名称',100),'claude-session',this.s.encrypt(automatic?{email,loginMode:'gmail_automatic',tier:'Free',inviteEnabled:false}:{email,sessionKey,inviteEnabled:input.inviteEnabled===true}),'available',null,null,this.now());this.s.audit(admin.id,'inventory.create',iid,{kind:'claude-session',manualAssignment:true});return {id:iid,testOnly:true};
    }
    const secret={username:text(input.username,'测试用户名',200),password:text(input.password,'测试密码',500),loginURL:input.loginURL||'',inviteURL:input.inviteURL||''};for(const key of ['loginURL','inviteURL'])if(secret[key]){let url;try{url=new URL(secret[key])}catch{}need(url&&url.protocol==='https:','登录和邀请链接必须为HTTPS')}
    for(const key of ['auxEmail','auxPassword']){need(input[key]===undefined||typeof input[key]==='string'&&input[key].length<=500,'辅助登录信息不正确');secret[key]=input[key]||''}
    need(!secret.auxPassword||secret.auxEmail,'辅助密码需要对应辅助邮箱');
    need(input.totpSecret===undefined||typeof input.totpSecret==='string','验证码密钥格式不正确');
    if(input.totpSecret){try{decodeBase32(input.totpSecret).fill(0)}catch{throw new Fault(400,'验证码密钥需为20–64字节的Base32测试密钥')};secret.totpSecret=input.totpSecret.toUpperCase().replace(/ /g,'').replace(/=+$/,'')}
    this.s.run('INSERT INTO inventory VALUES(?,?,?,?,?,?,?,?)',iid,text(input.label,'名称',100),'test-account',this.s.encrypt(secret),'available',null,null,this.now());this.s.audit(admin.id,'inventory.create',iid);return {id:iid,testOnly:true}}
  accounts(u){this.reconcileRenewals(u.id);return this.s.all('SELECT i.id,i.label,i.kind,i.state,i.license_id FROM inventory i JOIN licenses l ON l.id=i.license_id WHERE i.user_id=?',u.id).map(r=>({...r,entitlementActive:this.licenseActive(this.s.get('SELECT * FROM licenses WHERE id=?',r.license_id)),testOnly:true,externalLoginConfigured:this.s.decrypt(this.s.get('SELECT secret FROM inventory WHERE id=?',r.id).secret).loginMode==='gmail_automatic',loginMode:this.s.decrypt(this.s.get('SELECT secret FROM inventory WHERE id=?',r.id).secret).loginMode||'magic_link'}))}
  revealAccount(u,iid){this.reconcileRenewals(u.id);const i=this.owner(u,this.s.get('SELECT * FROM inventory WHERE id=?',iid));const l=this.s.get('SELECT * FROM licenses WHERE id=?',i.license_id);need(i.state==='assigned'&&this.licenseActive(l),'账号权益已失效',403);this.s.audit(u.id,'account.reveal',iid);const {username,password,loginURL,inviteURL}=this.s.decrypt(i.secret);return {username,password,loginURL,inviteURL,testOnly:true,warning:'仅测试库存，不代表真实第三方账号或登录成功。'}}
  assignAccount(admin,input){this.admin(admin);return this.s.transaction(()=>{const l=this.s.get('SELECT * FROM licenses WHERE id=?',text(input.licenseId,'授权',80));need(l&&this.licenseActive(l),'授权不可用',409);need((this.s.recordByID('license-terms',l.id+':terms')?.data||this.s.get('SELECT account FROM plans WHERE id=?',l.plan_id))?.account===1,'套餐不包含账号',409);need(!this.s.get("SELECT id FROM inventory WHERE license_id=? AND state='assigned'",l.id),'已分配账号，请走换号流程',409);const i=this.s.get('SELECT * FROM inventory WHERE id=?',text(input.inventoryId,'库存',80));need(i?.state==='available','库存不可用',409);this.s.run("UPDATE inventory SET state='assigned',license_id=?,user_id=? WHERE id=?",l.id,l.user_id,i.id);this.notice(l.user_id,'测试账号已准备','可以在账号交付中按需查看。');this.s.audit(admin.id,'inventory.assign',i.id);return {ok:true}})}
  replaceAccount(admin,input){this.admin(admin);return this.s.transaction(()=>{const old=this.s.get('SELECT * FROM inventory WHERE id=?',text(input.accountId,'原账号',80)),next=this.s.get('SELECT * FROM inventory WHERE id=?',text(input.inventoryId,'新库存',80));need(old?.state==='assigned'&&next?.state==='available','原账号或替换库存状态不正确',409);need(this.licenseActive(this.s.get('SELECT * FROM licenses WHERE id=?',old.license_id)),'授权已失效',409);this.s.run("UPDATE inventory SET state='assigned',license_id=?,user_id=? WHERE id=?",old.license_id,old.user_id,next.id);const oldSecret=this.s.decrypt(old.secret);if(old.kind==='claude-session')this.s.record('native-account-history',randomUUID(),old.user_id,{licenseId:old.license_id,retiredAt:this.now(),card:{id:old.id,label:old.label,email:oldSecret.email,tier:'Claude',state:'revoked',expiresAt:this.s.get('SELECT expires FROM licenses WHERE id=?',old.license_id).expires,hasInvite:false,loginMode:'magic_link'}});this.s.run("UPDATE inventory SET state='quarantine',license_id=NULL,user_id=NULL WHERE id=?",old.id);this.notice(old.user_id,'测试账号已替换',text(input.reason,'换号原因',1000));this.s.audit(admin.id,'inventory.replace',old.id,{replacement:next.id});this.afterSales.accountReplaced(admin,old.id,next.id,input.reason);return {ok:true}})}
  lineFeedback(secret,input){
    const {device}=this.deviceAuth(secret),requestId=text(input.requestId,'反馈编号',80);
    need(/^[a-zA-Z0-9-]{8,80}$/.test(requestId),'反馈编号不正确');
    const sampleCount=integer(input.sampleCount,'样本数',0,10000);
    need(typeof input.switched==='boolean','切换结果不正确');
    const exitId=input.exitId===undefined?null:text(input.exitId,'出口编号',80);
    if(exitId)this.owner({id:device.user_id},this.s.recordByID('exit',exitId));
    const rid='line-feedback-'+hash(device.id+':'+requestId),intent=JSON.stringify({sampleCount,switched:input.switched,exitId});
    const existing=this.s.recordByID('line-feedback',rid);
    if(existing){need(existing.data.intent===intent,'反馈编号已用于其他内容',409);return {ticketId:existing.data.ticketId,duplicate:true}}
    need(this.s.records('line-feedback',device.user_id).filter(r=>r.data.deviceId===device.id&&r.data.submittedAt>this.now()-3600000).length<5,'线路反馈过于频繁，请稍后重试',429);
    const tid=id(),body=`用户通过客户端报告线路不好用。\n当前出口内尝试替代线路：${input.switched?'已切换':'未切换'}。\n线路样本数：${sampleCount}。\n仅保存本机测试诊断摘要，不含节点地址、订阅或凭据。`;
    this.s.transaction(()=>{
      this.s.record('ticket',tid,device.user_id,{category:'速度慢或不稳定',title:'客户端线路反馈',state:'open',rating:null,messages:[{id:id(),author:device.user_id,role:'user',body,attachments:[],created:this.now()}]});
      this.s.record('line-feedback',rid,device.user_id,{deviceId:device.id,exitId,ticketId:tid,intent,submittedAt:this.now()});
      this.s.audit(device.user_id,'line.feedback',tid,{deviceId:device.id});
    });
    return {ticketId:tid,duplicate:false};
  }
  ticketMutation(u,scope,key,payload,work){
    if(key!==undefined)need(typeof key==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(key),'提交标识无效');
    return this.s.transaction(()=>{
      const rid=key===undefined?null:'ticket-submit:'+hash(u.id+':'+scope+':'+key.toLowerCase()),digest=hash(JSON.stringify(payload));
      const previous=rid&&this.s.recordByID('ticket-submit',rid);
      if(previous){this.owner(u,previous);need(previous.data.digest===digest,'此提交已处理，但内容与上次不同。请先刷新工单核对结果，再发起新回复。',409);return {...previous.data.result,duplicate:true}}
      const result=work();if(rid)this.s.record('ticket-submit',rid,u.id,{digest,result});return result;
    });
  }
  ticketAttachments(u,value){const attachments=value??[];need(Array.isArray(attachments)&&attachments.length<=5&&new Set(attachments).size===attachments.length,'附件数量过多或重复');for(const aid of attachments){need(typeof aid==='string','附件标识无效');this.owner(u,this.s.recordByID('attachment',aid))}return attachments}
  createTicket(u,input){
    const categories=['无法上网','担心真实IP暴露','速度慢或不稳定','网站或软件不可用','安装与升级','局域网','账户续费流量','换机激活','退款与账号售后','建议或其他'];need(categories.includes(input.category),'工单分类无效');
    const payload={category:input.category,title:text(input.title,'标题',120),body:text(input.body,'问题描述',10000),attachments:this.ticketAttachments(u,input.attachments)};
    return this.ticketMutation(u,'create',input.requestKey,payload,()=>{const tid=id();this.s.record('ticket',tid,u.id,{category:payload.category,title:payload.title,state:'open',rating:null,messages:[{id:id(),author:u.id,role:u.role,body:payload.body,attachments:payload.attachments,created:this.now()}]});this.s.audit(u.id,'ticket.create',tid);return {id:tid,state:'open'}});
  }
  ticket(u,tid){const r=this.s.recordByID('ticket',tid);need(r,'工单不存在',404);if(u.role!=='admin')this.owner(u,r);return {id:r.id,owner:r.owner,...r.data,created:r.created,updated:r.updated}}
  replyTicket(u,tid,input){
    this.ticket(u,tid);const payload={body:text(input.body,'回复',10000),attachments:this.ticketAttachments(u,input.attachments)};
    return this.ticketMutation(u,'reply:'+tid,input.requestKey,payload,()=>{const current=this.ticket(u,tid);need(current.state!=='closed','工单已关闭，请重新打开',409);const {id:_,owner,created,updated,...data}=current;const messageId=id();data.messages.push({id:messageId,author:u.id,role:u.role,...payload,created:this.now()});data.state=u.role==='admin'?'answered':'open';this.s.record('ticket',tid,owner,data);if(u.role==='admin')this.notice(owner,'工单收到回复',data.title,'ticket_reply');this.s.audit(u.id,'ticket.reply',tid);return {ok:true,messageId}});
  }
  ticketState(u,tid,input){return this.s.transaction(()=>{const t=this.ticket(u,tid);need(['closed','open'].includes(input.state),'状态不正确');if(input.rating!==undefined){integer(input.rating,'评价',1,5);need(u.id===t.owner,'只有工单提交者可以评价',403);need(input.state==='closed','关闭工单时才能评价',409);need(t.rating==null||t.rating===input.rating,'此工单已评价，不能重复修改',409)}const {id:_,owner,created,updated,...data}=t;const rating=input.rating??data.rating;if(data.state===input.state&&rating===data.rating)return {ok:true,duplicate:true};data.state=input.state;data.rating=rating;this.s.record('ticket',tid,owner,data);this.s.audit(u.id,'ticket.state',tid,{state:data.state});return {ok:true}})}
  attachment(u,input){
    let checked;try{checked=validateAttachment(input)}catch(error){throw new Fault(400,error.message)}
    const {name,mime,data,cleaned,image}=checked;
    const result=this.ticketMutation(u,'attachment',input.requestKey,{name,mime,hash:hash(data)},()=>{this.cleanUnusedAttachments(u);const aid=id(),sha256=hash(cleaned);this.s.record('attachment',aid,u.id,{name,mime,size:cleaned.length,sha256,...(image?{image}:{}),secret:this.s.encrypt(cleaned.toString('base64'))});return {id:aid,name,size:cleaned.length,sha256,...(image?{image}:{}),redacted:!cleaned.equals(data)}});
    need(this.s.recordByID('attachment',result.id),'附件已移除或过期，请重新选择文件',410);return result;
  }
  attachmentLinked(aid){return this.s.records('ticket').some(t=>t.data.messages.some(m=>m.attachments?.includes(aid)))}
  cleanUnusedAttachments(u){const unused=this.s.records('attachment',u.id).filter(r=>!this.attachmentLinked(r.id));let remaining=0;for(const r of unused){if(r.created<this.now()-86400000)this.s.run('DELETE FROM records WHERE kind=? AND id=?','attachment',r.id);else remaining++}need(remaining<100,'未提交附件过多，请移除不用的附件后再上传',409)}
  discardAttachment(u,aid){need(typeof aid==='string'&&/^[0-9a-f-]{36}$/i.test(aid),'附件标识不正确');return this.s.transaction(()=>{const r=this.s.recordByID('attachment',aid);if(!r)return {ok:true};this.owner(u,r);need(!this.attachmentLinked(aid),'附件已经属于已提交工单，请刷新工单核对',409);this.s.run('DELETE FROM records WHERE kind=? AND id=?','attachment',aid);this.s.audit(u.id,'attachment.discard',aid);return {ok:true}})}
  getAttachment(u,aid){const r=this.s.recordByID('attachment',aid);need(r,'附件不存在',404);if(r.owner!==u.id){need(this.s.records('ticket').some(t=>(u.role==='admin'||t.owner===u.id)&&t.data.messages.some(m=>m.attachments?.includes(aid))),'无权访问附件',403)}this.s.audit(u.id,'attachment.read',aid);return {name:r.data.name,mime:r.data.mime,base64:this.s.decrypt(r.data.secret)}}
  helpRevision(){return Number(this.s.get('SELECT value FROM meta WHERE key=?','help_revision')?.value||1)}
  helpItems(){return this.s.records('faq').filter(r=>r.data.published).map(r=>({id:r.id,title:r.data.title,body:r.data.body,version:r.data.version})).sort((a,b)=>a.id.localeCompare(b.id))}
  help(input){need(typeof input.nonce==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(input.nonce),'帮助请求标识无效');const issuedAt=this.now();return this.s.signed({schema:1,topic:'published-help',mode:this.mode,instanceId:this.s.keys.instanceId,revision:this.helpRevision(),nonce:input.nonce,issuedAt,expiresAt:issuedAt+60000,items:this.helpItems()})}
  saveContent(admin,kind,input){this.admin(admin);need(['faq','announcement'].includes(kind),'内容类型不正确');return this.s.transaction(()=>{const rid=input.id||id(),old=input.id?this.s.recordByID(kind,rid):null;if(input.id)need(old,'内容不存在',404);this.s.record(kind,rid,null,{title:text(input.title,'标题',150),body:text(input.body,'内容',20000),published:input.published===true,version:(old?.data.version||0)+1});if(kind==='faq'){const items=this.helpItems();need(items.length<=100&&Buffer.byteLength(JSON.stringify(items))<=512000,'已发布帮助内容过多，请缩短或撤下旧内容');this.s.run('INSERT OR REPLACE INTO meta VALUES(?,?)','help_revision',String(this.helpRevision()+1))}this.s.audit(admin.id,kind+'.save',rid);return {id:rid}})}
  plan(admin,input){this.admin(admin);const refundPolicy=input.refundPolicy??(input.days?'remaining_days':'full');need(['remaining_days','full'].includes(refundPolicy),'退款规则不正确');const managedNetworkPolicy=networkPolicy(input.managedNetworkPolicy===undefined&&input.id?this.s.recordByID('plan-usage',input.id+':usage')?.data.managedNetworkPolicy:input.managedNetworkPolicy),limitGB=integer(input.trafficLimitGB??0,'每月流量GB',0,1000000),pid=input.id||id();if(input.id)need(this.s.get('SELECT id FROM plans WHERE id=?',pid),'套餐不存在',404);return this.s.transaction(()=>{this.s.run('INSERT INTO plans VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,price=excluded.price,days=excluded.days,tier=excluded.tier,devices=excluded.devices,account=excluded.account,active=excluded.active',pid,text(input.name,'套餐名称',100),integer(input.price,'价格（分）',100,10000000),integer(input.days,'天数',0,3650),integer(input.tier,'等级',0,100),integer(input.devices,'设备数（每份授权仅一台）',1,1),input.account?1:0,input.active?1:0);this.s.record('plan-usage',pid+':usage',null,{managedNetworkPolicy,limitBytes:limitGB?limitGB*1000000000:null,managedExitSlots:integer(input.managedExitSlots??(input.account?1:0),'managedExitSlots',0,5),refundPolicy});this.s.audit(admin.id,'plan.save',pid);return {id:pid}})}
  adminData(u){this.admin(u);return {mode:this.mode,users:this.s.all('SELECT id,email,role,contact,created,disabled FROM users'),plans:this.plans(),orders:this.s.all('SELECT * FROM orders ORDER BY created DESC'),licenses:this.s.all('SELECT * FROM licenses').map(l=>this.safeLicense(l)),devices:this.s.all('SELECT id,user_id,license_id,name,platform,revoked,last_seen FROM devices'),inventory:this.s.all('SELECT id,label,kind,state,license_id,user_id FROM inventory').map(i=>({...i,loginMode:this.s.decrypt(this.s.get('SELECT secret FROM inventory WHERE id=?',i.id).secret).loginMode||'magic_link'})),refunds:this.s.records('refund').map(r=>({id:r.id,owner:r.owner,...r.data})),offline:this.s.records('offline').map(r=>({id:r.id,owner:r.owner,...r.data})),tickets:this.s.records('ticket').map(r=>({id:r.id,owner:r.owner,...r.data})),announcements:this.s.records('announcement').map(r=>({id:r.id,...r.data})),faq:this.s.records('faq').map(r=>({id:r.id,...r.data})),audit:this.s.all('SELECT * FROM audit ORDER BY id DESC LIMIT 200')}}
  browserTest(secret,input){
    const {device}=this.deviceAuth(secret),nonce=token(),rid=id();const expected=input.expectedIPv4||'';
    need(!expected||/^(?:\d{1,3}\.){3}\d{1,3}$/.test(expected)&&expected.split('.').every(v=>+v<=255),'预期IPv4无效');
    this.s.record('browser-test',rid,device.user_id,{deviceId:device.id,expectedIPv4:expected,nonceHash:hash(nonce),expires:this.now()+10*60000,state:'pending'});
    return {id:rid,nonce,expiresAt:this.now()+10*60000};
  }
  browserResult(input){
    const r=this.s.recordByID('browser-test',text(input.id,'检测编号',80));need(r,'检测会话不存在',404);
    need(typeof input.nonce==='string'&&hash(input.nonce)===r.data.nonceHash,'检测会话凭据错误',403);need(r.data.expires>this.now(),'检测会话已过期',410);need(r.data.state==='pending','检测结果已经提交',409);
    const value=input.result;need(value&&typeof value==='object'&&!Array.isArray(value),'缺少检测结果');
    const ip=value.ipv4||'',v6=value.ipv6||'';need(typeof ip==='string'&&ip.length<=60&&typeof v6==='string'&&v6.length<=100,'IP结果格式不正确');
    const candidates=value.candidates||[];need(Array.isArray(candidates)&&candidates.length<=40&&candidates.every(v=>typeof v==='string'&&v.length<=1000),'浏览器候选记录不正确');
    const result={ipv4:ip,ipv6:v6,candidates,userAgent:String(value.userAgent||'').slice(0,512),timezone:String(value.timezone||'').slice(0,100),errors:(Array.isArray(value.errors)?value.errors:[]).slice(0,10).map(v=>String(v).slice(0,300)),measuredAt:this.now()};
    this.s.record('browser-test',r.id,r.owner,{...r.data,state:'complete',result});return {ok:true};
  }
  getBrowserTest(secret,input){const {device}=this.deviceAuth(secret),r=this.s.recordByID('browser-test',text(input.id,'检测编号',80));need(r&&r.data.deviceId===device.id,'检测不属于当前设备',403);const {nonceHash,...data}=r.data;return {id:r.id,...data};}
  setUser(admin,input){this.admin(admin);need(input.userId!==admin.id,'不能停用当前管理员');const u=this.s.get('SELECT * FROM users WHERE id=?',text(input.userId,'用户',80));need(u&&u.role!=='admin','仅可管理普通用户',404);need(typeof input.disabled==='boolean','停用状态不正确');this.s.transaction(()=>{this.s.run('UPDATE users SET disabled=? WHERE id=?',input.disabled?1:0,u.id);if(input.disabled)this.s.run('DELETE FROM sessions WHERE user_id=?',u.id);this.s.bump();this.s.audit(admin.id,'user.status',u.id,{disabled:input.disabled})});return {ok:true}}
}
