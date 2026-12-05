"""Shared login-mail configuration and legacy internal helpers. Public manual-pickup routes are closed."""
import hashlib,json,secrets,threading,time
import integration_config as config
import pickup
from mailbox_codes import read_email,MailboxError,sender_options
from operations import OpsError

_grants={};_lock=threading.RLock()

def settings(account):
    cfg=config.load();mail=cfg.get('mail',{});p=cfg.get('pickup',{});f=p.get('forwarded',{})
    if p.get('customer_login_enabled') is not True:raise OpsError('后台自动邮件验证尚未开启',409)
    if mail.get('provider')!='cloudflare' or p.get('imap_host')!='imap.gmail.com' or not mail.get('domain') or account['email'].rsplit('@',1)[-1].lower()!=mail['domain'].lower() or f.get('domain')!=mail['domain'] or f.get('login_address','').lower()!=mail.get('forward_to','').lower():raise OpsError('此账号的登录邮箱尚未接通',409)
    if account['product_id'] not in config.sender_products(f):raise OpsError('此产品的官方登录邮件尚未完成适配',409)
    try:password=config.secret(f.get('password_file',''))
    except (config.ConfigError,OSError):raise OpsError('登录取件暂不可用，请联系商家',503)
    if not password:raise OpsError('登录取件暂不可用，请联系商家',503)
    fingerprint=hashlib.sha256(json.dumps([mail,p,hashlib.sha256(password.encode()).hexdigest()],sort_keys=True).encode()).hexdigest()
    return f,password,fingerprint

def enabled_record(c,account):
    record=c.execute('SELECT version,email_login FROM account_credentials WHERE account_id=?',(account['id'],)).fetchone()
    if not record or not record['email_login']:raise OpsError('商家尚未为此账号启用登录取件',409)
    return record

def cleanup():
    for key in [k for k,g in _grants.items() if g['expires_at']<=int(time.time())]:_grants.pop(key,None)

def start(c,user,ident,h):
    account=pickup.entitled(c,user,ident);record=enabled_record(c,account);_,_,fingerprint=settings(account)
    now=int(time.time());token=secrets.token_urlsafe(32)
    with _lock:
        cleanup()
        for key in [k for k,g in _grants.items() if g['session']==user['token_hash']]:_grants.pop(key,None)
        if len(_grants)>=10000:raise OpsError('当前取件请求较多，请稍后再试',429)
        _grants[hashlib.sha256(token.encode()).hexdigest()]={'user':user['id'],'session':user['token_hash'],'account':ident,'email':account['email'],'order':account['order_id'],'version':account['version'],'credentials_version':record['version'],'config':fingerprint,'since':now,'expires_at':min(now+300,account['expires_at']),'busy':False}
    h.event_audit(c,user,'customer_login_mail_started',ident)
    return {'request_token':token,'account_id':ident,'email':account['email'],'login_url':pickup.LOGIN[account['product_id']],'server_time':now,'expires_at':min(now+300,account['expires_at'])}

def grant(c,user,token):
    if not isinstance(token,str) or not 20<=len(token)<=100:raise OpsError('取件请求已失效，请重新开始',403)
    key=hashlib.sha256(token.encode()).hexdigest()
    with _lock:
        cleanup();g=_grants.get(key)
        if not g or g['user']!=user['id'] or g['session']!=user['token_hash']:raise OpsError('取件请求已失效，请重新开始',403)
        g=dict(g)
    account=pickup.entitled(c,user,g['account']);record=enabled_record(c,account)
    if account['version']!=g['version'] or account['order_id']!=g['order'] or account['email']!=g['email'] or record['version']!=g['credentials_version']:raise OpsError('账号交付状态已变化，请重新核对',403)
    if not c.execute('SELECT 1 FROM sessions WHERE token_hash=? AND expires_at>?',(user['token_hash'],int(time.time()))).fetchone():raise OpsError('请重新登录',403)
    f,password,fingerprint=settings(account)
    if fingerprint!=g['config']:raise OpsError('取件配置已变化，请重新开始',403)
    return key,g,account,f,password

def status(c,user,token,hide=False):
    key,g,*_=grant(c,user,token)
    if hide:
        with _lock:_grants.pop(key,None)
    return {'valid':not hide,'expires_at':g['expires_at'],'server_time':int(time.time())}

def retrieve(connect,user,token):
    with connect() as c:key,g,account,f,password=grant(c,user,token)
    with _lock:
        current=_grants.get(key)
        if not current or current['busy']:raise OpsError('取件正在进行或已失效，请稍后再试',409)
        current['busy']=True
    try:
        result=read_email(account['email'],password,f.get('allowed_senders',{}).get(account['product_id'],[]),host='imap.gmail.com',login_address=f['login_address'],since=g['since'],allow_claude_links=account['product_id']=='claude',**sender_options(f,account['product_id']))
        with connect() as c:
            grant(c,user,token)
            c.execute('INSERT INTO audit(actor_id,action,target,created_at) VALUES(?,?,?,?)',(user['id'],'customer_login_mail_read',account['id'],int(time.time())))
        # Return only the parser's small, scoped result, never raw mail or shared credentials.
        out={k:result[k] for k in ('code','kind','login_url','received_at','note') if k in result}
        if result.get('code') or result.get('login_url'):
            out['display_until']=min(int(result['display_until']),int(time.time())+60,g['expires_at'])
            out['note']='仅用于当前已分配账号的本次官方登录；实际有效期以平台为准。'
        return dict(out,account_id=account['id'],server_time=int(time.time()))
    except MailboxError as error:raise OpsError(str(error),error.status)
    finally:
        with _lock:
            if key in _grants:_grants[key]['busy']=False
