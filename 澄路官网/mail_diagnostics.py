"""Admin-triggered bounded, read-only mail connection diagnostics. No mail is fetched."""
import copy,hashlib,imaplib,json,ssl,threading,time
import integration_config as config
from cloudflare_mail import Cloudflare,RoutingError
from operations import OpsError

_lock=threading.Lock();_last=None

def fingerprint(cfg):
    # Invalidate cached evidence on configuration changes or credential replacement.
    selected={k:cfg.get(k,{}) for k in ('mail','pickup')};files=[]
    for path in (cfg.get('mail',{}).get('api_key_file'),cfg.get('pickup',{}).get('forwarded',{}).get('password_file')):
        try:value=config.secret(path);files.append(hashlib.sha256(value.encode()).hexdigest())
        except (config.ConfigError,OSError):files.append(None)
    return hashlib.sha256(json.dumps([selected,files],sort_keys=True).encode()).hexdigest()

def latest(cfg=None):
    cfg=config.load() if cfg is None else cfg
    item=_last
    if item is None or item[0]!=fingerprint(cfg):return None
    result=copy.deepcopy(item[1]);result['stale']=time.time()-result['checked_at']>300
    return result

def check():
    global _last
    if not _lock.acquire(blocking=False):raise OpsError('收信连接正在检查，请稍后刷新',409)
    try:
        cfg=config.load();signature=fingerprint(cfg);mail=cfg.get('mail',{});pickup=cfg.get('pickup',{});forwarded=pickup.get('forwarded',{})
        if mail.get('provider')!='cloudflare':raise OpsError('当前连接检查适用于 Cloudflare 转发与 Gmail 取件',409)
        result={'checked_at':int(time.time()),'stale':False,'domain':mail.get('domain',''),'forward_to':mail.get('forward_to',''),'domain_status':'unknown','routing_ready':False,'gmail_login':False,'real_message_verified':False,'sender_products':config.sender_products(forwarded),'checks':[]}
        def record(name,state,message):result['checks'].append({'name':name,'state':state,'message':message})
        try:
            client=Cloudflare(mail,config.secret(mail.get('api_key_file','')))
            zone=client.request(client.base)['result']
            if zone.get('name')!=mail.get('domain'):raise RoutingError('Zone ID 对应的域名与配置不一致')
            result['domain_status']=zone.get('status','unknown')
            if result['domain_status']!='active':
                record('域名激活','pending','Cloudflare 域名尚未激活，请等待或核对注册商的域名服务器设置')
                record('邮件转发','pending','域名激活后才能验证 Catch-all 和转发目的地址')
            else:
                record('域名激活','passed','Cloudflare 已确认目标域名为 active')
                client.domain(mail['domain']);result['routing_ready']=True
                record('邮件转发','passed','Catch-all 已指向已验证的目标邮箱；每个地址仍需核对专门规则')
        except (RoutingError,config.ConfigError,OSError,KeyError,TypeError):
            record('邮件转发','failed','Cloudflare 查询或路由核验未通过；请核对只读令牌、域名状态和转发配置后重试')
        client=None
        try:
            if pickup.get('imap_host')!='imap.gmail.com' or not mail.get('forward_to') or forwarded.get('login_address','').lower()!=mail['forward_to'].lower() or forwarded.get('domain')!=mail.get('domain'):raise config.ConfigError('目标配置不一致')
            password=config.secret(forwarded.get('password_file',''))
            if not password:raise config.ConfigError('密码为空')
            client=imaplib.IMAP4_SSL('imap.gmail.com',993,ssl_context=ssl.create_default_context(),timeout=10)
            client.login(forwarded['login_address'],password.replace(' ',''))
            status,_=client.select('INBOX',readonly=True)
            if status!='OK':raise imaplib.IMAP4.error('INBOX unavailable')
            result['gmail_login']=True;record('Gmail 程序收信','passed','已通过 TLS 登录并只读打开收件箱；本次未读取邮件内容')
        except config.ConfigError:record('Gmail 程序收信','pending','程序收信凭据或目标配置尚未接通，请完成 Gmail 授权')
        except (imaplib.IMAP4.error,OSError,KeyError):record('Gmail 程序收信','failed','Gmail 身份验证或连接未通过，请核对应用专用密码、两步验证及网络')
        finally:
            if client:
                try:client.logout()
                except Exception:pass
        record('官方发件地址','passed' if result['sender_products'] else 'pending','已配置完整发件地址或经验证的规则：'+', '.join(result['sender_products']) if result['sender_products'] else '尚未登记实际官方邮件的完整发件地址或已验证规则')
        record('真实验证码投递','pending','连接检查不会发送或读取验证码；需另用实际注册邮件验收')
        result['connection_ready']=result['routing_ready'] and result['gmail_login'] and bool(result['sender_products'])
        if fingerprint(config.load())!=signature:raise OpsError('检查期间配置已变化，请重新检查',409)
        _last=(signature,copy.deepcopy(result));return result
    finally:_lock.release()
