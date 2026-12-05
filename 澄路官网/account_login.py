"""Short-lived handoff from an owned website account to an isolated native login view."""
import hashlib,secrets,threading,time
import account_vault,pickup,customer_login_mail
from mailbox_codes import read_email,MailboxError,sender_options
from operations import OpsError

_lock=threading.RLock();_tickets={};_access={}
TERMINAL={'ready','needs_operator','cancelled'}
REASONS={'verification_required':'官方要求进一步验证','login_unavailable':'官方登录暂不可用','identity_unverified':'未核对到当前账号身份','mail_unavailable':'登录邮件尚未接通或未收到','connection_unavailable':'客户端网络防护未就绪','cancelled':'本次登录已关闭','access_changed':'账号权限或交付资料已变化'}
def initialize(c):
    c.execute('''CREATE TABLE IF NOT EXISTS account_login_attempts(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),account_id TEXT NOT NULL REFERENCES account_inventory(id),state TEXT NOT NULL,reason TEXT NOT NULL DEFAULT '',created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL)''')
    if 'expires_at' not in {r[1] for r in c.execute('PRAGMA table_info(account_login_attempts)')}:
        c.execute('ALTER TABLE account_login_attempts ADD COLUMN expires_at INTEGER NOT NULL DEFAULT 0')
        # Existing records used a five-minute window from creation.
        c.execute('UPDATE account_login_attempts SET expires_at=created_at+300')
SUPPORTED_PRODUCTS={'claude'}
def require_configuration(account,record):
    values=dict(record or {})
    if account['product_id'] not in SUPPORTED_PRODUCTS:raise OpsError('此产品的一键登录尚未完成适配',409)
    if not values.get('client_login'):raise OpsError('待准备客户端一键登录方式',409)
    if values.get('email_login'):customer_login_mail.settings(account)
def prepared(account,values):
    require_configuration(account,values)
    if not values.get('session_key') and not values.get('email_login'):raise OpsError('账号登录资料尚未准备完成',409)
def fingerprint(account,values):
    return customer_login_mail.settings(account)[2] if values.get('email_login') else ''
def digest(token):return hashlib.sha256(token.encode()).hexdigest()
def clean():
    stamp=time.time()
    for items in (_tickets,_access):
        for k in [k for k,v in items.items() if v['expires']<=stamp]:items.pop(k,None)
def mark(c,g,state,reason=''):
    c.execute('UPDATE account_login_attempts SET state=?,reason=?,updated_at=?,expires_at=? WHERE id=?',(state,reason,int(time.time()),g['expires'],g['attempt']))
def start(c,user,ident,directory,h):
    account=pickup.entitled(c,user,ident);record,values=account_vault.stored_values(c,account,directory);prepared(account,values)
    now=int(time.time());ticket=secrets.token_urlsafe(32);ident='AL'+secrets.token_hex(12)
    g={'user':user['id'],'session':user['token_hash'],'account':account['id'],'order':account['order_id'],'version':account['version'],'credentials_version':record['version'],'email':account['email'],'config':fingerprint(account,values),'since':now,'expires':min(now+60,account['expires_at']),'attempt':ident,'busy':False,'last_mail':None}
    with _lock:
        clean()
        if len(_tickets)+len(_access)>=10000:raise OpsError('登录请求较多，请稍后重试',429)
        for items in (_tickets,_access):
            for key in [key for key,v in items.items() if v['account']==g['account'] and v['user']==g['user']]:
                mark(c,items.pop(key),'cancelled','已由新的登录请求替代')
        _tickets[digest(ticket)]=g
    c.execute('INSERT INTO account_login_attempts(id,user_id,account_id,state,reason,created_at,updated_at,expires_at) VALUES(?,?,?,?,?,?,?,?)',(ident,user['id'],account['id'],'waiting_client','',now,now,g['expires']))
    h.event_audit(c,user,'account_login_started',account['id'])
    return {'ticket':ticket,'expires_at':g['expires'],'account_id':account['id']}
def current(c,g,directory):
    if 'device' in g:
        import client_login
        d,l,user=client_login.bound(c,g['device'],g['device_token_hash'])
        if user['id']!=g['user'] or l['id']!=g['license'] or l['order_id']!=g['order']:raise OpsError('设备所属授权已变化',403)
        account=client_login.account(c,l,g['account'])
    else:
        session=c.execute('SELECT u.*,s.token_hash FROM users u JOIN sessions s ON s.user_id=u.id WHERE s.token_hash=? AND s.expires_at>?',(g['session'],int(time.time()))).fetchone()
        if not session or session['id']!=g['user']:raise OpsError('登录授权已失效',403)
        account=pickup.entitled(c,session,g['account'])
    record,values=account_vault.stored_values(c,account,directory)
    if (account['version'],account['order_id'],account['email'],record['version'])!=(g['version'],g['order'],g['email'],g['credentials_version']):raise OpsError('账号权限或资料已变化',403)
    prepared(account,values)
    if fingerprint(account,values)!=g['config']:raise OpsError('登录配置已变化',403)
    return account,values

def start_device(c,bearer,data,directory,h):
    """Device-scoped ticket for the existing automatic native login window."""
    import client_login
    d,l,user=client_login.auth(c,bearer);account=client_login.account(c,l,data.get('accountId'))
    record,values=account_vault.stored_values(c,account,directory);prepared(account,values)
    if not values.get('email_login'):raise OpsError('此账号尚未启用自动邮件登录',409)
    now=int(time.time())
    if c.execute('SELECT COUNT(*) FROM account_login_attempts WHERE user_id=? AND created_at>?',(user['id'],now-3600)).fetchone()[0]>=10:raise OpsError('每小时最多发起 10 次自动登录',429)
    ticket=secrets.token_urlsafe(32);ident='AL'+secrets.token_hex(12)
    g={'user':user['id'],'device':d['id'],'device_token_hash':d['token_hash'],'license':l['id'],
       'account':account['id'],'order':account['order_id'],'version':account['version'],
       'credentials_version':record['version'],'email':account['email'],'config':fingerprint(account,values),
       'since':now,'expires':min(now+60,account['expires_at'],l['expires'] or now+60),
       'attempt':ident,'busy':False,'last_mail':None}
    with _lock:
        clean()
        if len(_tickets)+len(_access)>=10000:raise OpsError('登录请求较多，请稍后重试',429)
        for items in (_tickets,_access):
            for key in [key for key,v in items.items() if v['account']==g['account'] and v['user']==g['user']]:
                mark(c,items.pop(key),'cancelled','已由新的登录请求替代')
        _tickets[digest(ticket)]=g
    c.execute('INSERT INTO account_login_attempts(id,user_id,account_id,state,reason,created_at,updated_at,expires_at) VALUES(?,?,?,?,?,?,?,?)',(ident,user['id'],account['id'],'waiting_client','',now,now,g['expires']))
    h.event_audit(c,user,'device_account_login_started',account['id'])
    return {'ticket':ticket,'expires_at':g['expires'],'account_id':account['id']}

def claim(c,ticket,directory):
    if not isinstance(ticket,str) or not 20<=len(ticket)<=100:raise OpsError('登录凭证无效',403)
    with _lock:
        clean();g=_tickets.pop(digest(ticket),None)
        if not g:raise OpsError('登录凭证已失效，请重新点击一键登录',403)
        account,values=current(c,g,directory);token=secrets.token_urlsafe(32);g['expires']=min(int(time.time())+300,account['expires_at']);_access[digest(token)]=g
    mark(c,g,'connecting')
    return {'access_token':token,'attempt_id':g['attempt'],'email':account['email'],'product_id':account['product_id'],'login_url':'https://claude.ai/login','session_key':'' if 'device' in g else values.get('session_key',''),'email_login':bool(values.get('email_login')),'expires_at':g['expires']}
def grant(c,token,directory):
    if not isinstance(token,str) or not 20<=len(token)<=100:raise OpsError('登录授权无效',403)
    with _lock:
        clean();g=_access.get(digest(token))
        if not g:raise OpsError('登录授权已失效',403)
        g=dict(g)
    current(c,g,directory)
    return g

def status(c,token,directory):
    g=grant(c,token,directory)
    row=c.execute('SELECT state FROM account_login_attempts WHERE id=?',(g['attempt'],)).fetchone()
    if row and row['state']=='ready':
        account,_=current(c,g,directory)
        with _lock:
            if digest(token) in _access:
                g['expires']=min(int(time.time())+300,account['expires_at']);_access[digest(token)]['expires']=g['expires']
    return {'valid':True,'expires_at':g['expires']}
def report(c,token,data,directory):
    g=grant(c,token,directory);state=data.get('state');reason=data.get('reason','')
    if state not in {'waiting_mail',*TERMINAL} or reason not in {'',*REASONS}:raise OpsError('登录状态不正确')
    previous=c.execute('SELECT state FROM account_login_attempts WHERE id=?',(g['attempt'],)).fetchone()['state']
    if previous in {'needs_operator','cancelled'} and state!=previous:raise OpsError('本次登录任务已经结束',409)
    if previous=='ready' and state=='waiting_mail':raise OpsError('已登录会话不能重新取件',409)
    if state=='ready' and data.get('verified_email')!=g['email']:raise OpsError('账号身份未通过核对',409)
    if state=='ready':note='客户端报告：邮箱身份与已登录界面匹配；不证明会员权益'
    else:note=REASONS.get(reason,'')
    mark(c,g,state,note)
    # Ready capabilities retain a renewable short lease solely for revocation checks.
    if state in {'needs_operator','cancelled'}:
        with _lock:_access.pop(digest(token),None)
    return {'ok':True}
def mail(connect,token,directory):
    with connect() as c:
        g=grant(c,token,directory);account,values=current(c,g,directory)
        if not values.get('email_login'):raise OpsError('商家正在处理登录状态',409)
        f,password,_=customer_login_mail.settings(account)
        row=c.execute('SELECT state FROM account_login_attempts WHERE id=?',(g['attempt'],)).fetchone()
        if row['state'] in TERMINAL:raise OpsError('本次登录任务已经结束',409)
    key=digest(token)
    with _lock:
        live=_access.get(key)
        if not live or live['busy'] or (live['last_mail'] is not None and time.monotonic()-live['last_mail']<5):raise OpsError('请稍后重试',429)
        live['busy']=True;live['last_mail']=time.monotonic()
    try:
        result=read_email(account['email'],password,f.get('allowed_senders',{}).get(account['product_id'],[]),host='imap.gmail.com',login_address=f['login_address'],since=g['since'],allow_claude_links=True,**sender_options(f,account['product_id']))
        with connect() as c:
            grant(c,token,directory)
            if c.execute('SELECT state FROM account_login_attempts WHERE id=?',(g['attempt'],)).fetchone()['state'] in TERMINAL:raise OpsError('本次登录任务已经结束',409)
            mark(c,g,'waiting_mail')
        out={k:result[k] for k in ('code','login_url','received_at') if k in result}
        out['email']=account['email']
        if result.get('code') or result.get('login_url'):
            out['display_until']=min(int(result.get('display_until',0)),int(time.time())+60,g['expires'])
        return out
    except MailboxError:raise OpsError('自动登录暂未完成，商家可查看取件状态',503)
    finally:
        with _lock:
            if key in _access:_access[key]['busy']=False

def listing(c):
    stamp=int(time.time())
    c.execute("UPDATE account_login_attempts SET state='needs_operator',reason='客户端未在时限内完成登录',updated_at=? WHERE state IN ('waiting_client','connecting','waiting_mail') AND expires_at<=?",(stamp,stamp))
    return {'attempts':[dict(r) for r in c.execute('SELECT x.*,a.email,a.product_id FROM account_login_attempts x JOIN account_inventory a ON a.id=x.account_id ORDER BY x.created_at DESC,x.rowid DESC LIMIT 100')]}
