"""Device-scoped, single-use Claude handoff. No session keys leave this module."""
import hashlib,json,re,secrets,time
import client_authority,service_lifecycle
from operations import OpsError
from client_login_mail import read_login_mail,allows_link

TARGETS={'orders':'/account.html?view=orders','tickets':'/account.html?view=tickets','renew':'/account.html?view=orders&renew=1'}

def initialize(c):
    if 'revoked' not in {r[1] for r in c.execute('PRAGMA table_info(client_devices)')}:c.execute('ALTER TABLE client_devices ADD COLUMN revoked INTEGER NOT NULL DEFAULT 0')
    c.executescript('''
    CREATE TABLE IF NOT EXISTS client_customer_status(user_id TEXT PRIMARY KEY REFERENCES users(id),banned INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE IF NOT EXISTS client_login_waits(id TEXT PRIMARY KEY,device_id TEXT NOT NULL,token_hash TEXT NOT NULL,account_id TEXT NOT NULL,context TEXT NOT NULL,kind TEXT NOT NULL,state TEXT NOT NULL,created INTEGER NOT NULL,expires INTEGER NOT NULL,next_poll INTEGER NOT NULL DEFAULT 0,busy_until INTEGER NOT NULL DEFAULT 0);
    CREATE INDEX IF NOT EXISTS client_login_device_created ON client_login_waits(device_id,created);
    CREATE TABLE IF NOT EXISTS client_login_consumed(digest TEXT PRIMARY KEY,consumed INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS client_web_tickets(digest TEXT PRIMARY KEY,device_id TEXT NOT NULL,token_hash TEXT NOT NULL,target TEXT NOT NULL,expires INTEGER NOT NULL,consumed INTEGER NOT NULL DEFAULT 0);
    ''')
    columns={r[1] for r in c.execute('PRAGMA table_info(client_web_tickets)')}
    for key in ('user_id','license_id'):
        if key not in columns:c.execute('ALTER TABLE client_web_tickets ADD COLUMN '+key+" TEXT NOT NULL DEFAULT ''")

def auth(c,bearer):
    d,l=client_authority.device(c,bearer)
    return authenticated(c,d,l)

def bound(c,device_id,token_hash):
    """Revalidate a previously authenticated device without retaining its token."""
    client_authority.require_enabled()
    d=c.execute('SELECT * FROM client_devices WHERE id=? AND token_hash=?',(device_id,token_hash)).fetchone()
    if not d:raise OpsError('设备绑定已变化，请重新登录',403)
    l=client_authority._live(c,c.execute('SELECT * FROM client_licenses WHERE id=?',(d['license_id'],)).fetchone())
    return authenticated(c,d,l)

def authenticated(c,d,l):
    user=c.execute('SELECT * FROM users WHERE id=?',(l['user_id'],)).fetchone()
    if d['revoked'] or not d['request_key']:raise OpsError('设备已撤销，请重新绑定',403)
    if not user or user['role']!='customer' or c.execute('SELECT 1 FROM client_customer_status WHERE user_id=? AND banned!=0',(l['user_id'],)).fetchone():raise OpsError('所属客户已封禁或不可用',403)
    return d,l,user

def account(c,l,ident,active=True):
    a=c.execute("SELECT * FROM account_inventory WHERE id=? AND order_id=? AND product_id='claude'",(ident,l['order_id'])).fetchone()
    if not a:raise OpsError('账号不属于本机绑定授权',403)
    if active and (a['status']!='assigned' or not a['expires_at'] or a['expires_at']<=int(time.time()) or service_lifecycle.blocked(c,l['order_id'],'membership')):raise OpsError('账号未分配、已到期、停用或正在退款',403)
    return a

def context(c,a):
    cred=c.execute('SELECT version FROM account_credentials WHERE account_id=?',(a['id'],)).fetchone()
    return json.dumps([a['order_id'],a['email'],a['version'],a['expires_at'],cred['version'] if cred else None])

def display_state(a,stamp):
    """History age belongs to the transition, never a future subscription end.

    Old rows lacking a transition event use their original creation timestamp;
    viewing a record or restarting the service must not invent a recent event.
    """
    state=a['status']
    if state=='assigned' and (not a['expires_at'] or a['expires_at']<=stamp):state='expired'
    if state=='assigned':return state
    ended=(a['expires_at'] if state=='expired' else a['state_changed_at']) or a['created_at']
    if not stamp-30*86400<=ended<=stamp+5:return None
    return state

def listing(c,bearer,directory=None):
    d,l,u=auth(c,bearer);now=int(time.time());rows=[]
    for a in c.execute("""SELECT a.*,(SELECT MAX(e.created_at) FROM inventory_events e
        WHERE e.account_id=a.id AND e.action=CASE a.status WHEN 'revoked' THEN 'revoke' WHEN 'disabled' THEN 'disable' END) AS state_changed_at
        FROM account_inventory a WHERE a.order_id=? AND a.product_id='claude' ORDER BY a.created_at DESC,a.id""",(l['order_id'],)):
        state=display_state(a,now)
        if state is None:continue
        if service_lifecycle.blocked(c,l['order_id'],'membership'):state='refund_pending'
        invite=False;tier="Claude"
        if directory and state=='assigned':
            import account_vault
            try:
                _,credentials=account_vault.stored_values(c,a,directory)
                invite=allows_link(credentials.get('pickup_url'),'invite')
                tier=credentials.get('tier','Claude')
            except OpsError:pass
        import customer_assignments
        customer_assignments.received(c,d,a)
        cred=c.execute('SELECT email_login,client_login FROM account_credentials WHERE account_id=?',(a['id'],)).fetchone()
        login_mode='gmail_automatic' if cred and cred['email_login'] and cred['client_login'] else 'magic_link'
        rows.append({'id':a['id'],'label':'Claude','email':a['email'],'tier':tier,'state':state,'expiresAt':a['expires_at']*1000 if a['expires_at'] else None,'hasInvite':invite and state=='assigned','loginMode':login_mode})
    return {'accounts':rows}

def start(c,bearer,data):
    d,l,u=auth(c,bearer);kind=data.get('kind');a=account(c,l,data.get('accountId'));stamp=int(time.time())
    if kind not in ('login','invite'):raise OpsError('登录类型无效')
    if c.execute('SELECT COUNT(*) FROM client_login_waits WHERE device_id=? AND created>?',(d['id'],stamp-3600)).fetchone()[0]>=10:raise OpsError('本设备每小时最多发起 10 次登录等待',429)
    c.execute("UPDATE client_login_waits SET state='cancelled' WHERE account_id=? AND state='waiting'",(a['id'],))
    ident=secrets.token_urlsafe(32);expiry=min(stamp+120,a['expires_at'],l['expires'] or stamp+120)
    c.execute('INSERT INTO client_login_waits(id,device_id,token_hash,account_id,context,kind,state,created,expires) VALUES(?,?,?,?,?,?,?,?,?)',(ident,d['id'],d['token_hash'],a['id'],context(c,a),kind,'waiting',stamp,expiry))
    return {'requestId':ident,'email':a['email'],'loginURL':'https://claude.ai/login','expiresAt':expiry*1000}

def request(c,bearer,data):
    d,l,u=auth(c,bearer);r=c.execute('SELECT * FROM client_login_waits WHERE id=? AND device_id=?',(data.get('requestId'),d['id'])).fetchone()
    if not r or r['token_hash']!=d['token_hash']:raise OpsError('等待会话不属于本设备或已失效',403)
    a=account(c,l,r['account_id'])
    if context(c,a)!=r['context']:raise OpsError('账号分配或凭据已变化，请重新开始',403)
    return r,a

def cancel(c,bearer,data):
    r,a=request(c,bearer,data)
    c.execute("UPDATE client_login_waits SET state='cancelled' WHERE id=? AND state='waiting'",(r['id'],))
    return {'state':'ended'}

def poll(connect,bearer,data,reader=None):
    stamp=int(time.time())
    with connect() as c:
        c.execute('BEGIN IMMEDIATE');r,a=request(c,bearer,data)
        if r['state']!='waiting' or r['expires']<=stamp:
            c.execute("UPDATE client_login_waits SET state='expired' WHERE id=? AND state='waiting'",(r['id'],));return {'state':'ended'}
        waiting={'state':'waiting','remainingSeconds':max(0,r['expires']-stamp)}
        if r['next_poll']>stamp or r['busy_until']>stamp:return waiting
        c.execute('UPDATE client_login_waits SET next_poll=?,busy_until=? WHERE id=?',(stamp+5,stamp+30,r['id']))
        consumed={x[0] for x in c.execute('SELECT digest FROM client_login_consumed')};snapshot=dict(r);a=dict(a)
    try:result=(reader or read_login_mail)(a,snapshot['created'],snapshot['kind'],consumed)
    except Exception:
        with connect() as c:c.execute('UPDATE client_login_waits SET busy_until=0 WHERE id=?',(snapshot['id'],))
        raise OpsError('官方邮件读取暂未完成，请检查邮箱配置后重试',503)
    with connect() as c:
        c.execute('BEGIN IMMEDIATE');r,a=request(c,bearer,data);now=int(time.time())
        c.execute('UPDATE client_login_waits SET busy_until=0 WHERE id=?',(r['id'],))
        if r['state']!='waiting' or r['expires']<=now:return {'state':'ended'}
        if not result:return {'state':'waiting','remainingSeconds':r['expires']-now}
        extra=result.get('replayDigests',[])
        if not isinstance(extra,list) or len(extra)>2:raise OpsError('登录邮件格式未通过校验',503)
        digests=[result.get('messageDigest')]+extra
        if not allows_link(result.get('url'),r['kind']) or any(not isinstance(d,str) or not re.fullmatch(r'[a-f0-9]{64}',d) for d in digests):raise OpsError('登录邮件格式未通过校验',503)
        if any(c.execute('SELECT 1 FROM client_login_consumed WHERE digest=?',(d,)).fetchone() for d in digests):return {'state':'waiting','remainingSeconds':r['expires']-now}
        for digest in set(digests):c.execute('INSERT INTO client_login_consumed VALUES(?,?)',(digest,now))
        c.execute("UPDATE client_login_waits SET state='delivered' WHERE id=? AND state='waiting'",(r['id'],))
        return {'state':'ready','url':result['url']}

def web_start(c,bearer,data,origin):
    d,l,u=auth(c,bearer);target=data.get('target')
    if target not in TARGETS:raise OpsError('仅可跳转续费、工单或订单页')
    token=secrets.token_urlsafe(32);expires=int(time.time())+60
    c.execute('DELETE FROM client_web_tickets WHERE expires<?',(int(time.time()),))
    c.execute('INSERT INTO client_web_tickets(digest,device_id,token_hash,target,expires,user_id,license_id,consumed) VALUES(?,?,?,?,?,?,?,0)',(client_authority.digest(token),d['id'],d['token_hash'],target,expires,u['id'],l['id']))
    return {'url':origin+'/client-login.html#ticket='+token,'expiresAt':expires*1000}

def web_consume(c,data):
    token=data.get('ticket')
    if not isinstance(token,str) or len(token)>100:raise OpsError('免登票据无效',403)
    r=c.execute('SELECT * FROM client_web_tickets WHERE digest=?',(client_authority.digest(token),)).fetchone()
    if not r or r['consumed'] or r['expires']<=int(time.time()):raise OpsError('免登票据已使用或过期',403)
    d=c.execute('SELECT * FROM client_devices WHERE id=?',(r['device_id'],)).fetchone()
    if not d or d['token_hash']!=r['token_hash'] or d['license_id']!=r['license_id']:raise OpsError('设备绑定已改变',403)
    # Reuse the same entitlement checks without retaining the raw device token.
    l=client_authority._live(c,c.execute('SELECT * FROM client_licenses WHERE id=?',(d['license_id'],)).fetchone())
    u=c.execute('SELECT * FROM users WHERE id=?',(l['user_id'],)).fetchone()
    if d['revoked'] or not d['request_key'] or not u or u['id']!=r['user_id'] or u['role']!='customer' or c.execute('SELECT 1 FROM client_customer_status WHERE user_id=? AND banned!=0',(l['user_id'],)).fetchone():raise OpsError('客户或设备已停用',403)
    target=TARGETS[r['target']]
    if r['target']=='renew':
        # Derive context from the revalidated device license, never from a
        # client-supplied order or redirect. The ID is not an access credential.
        order=l['order_id']
        if not isinstance(order,str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,80}',order):raise OpsError('绑定订单不可用，请联系售后',403)
        target+='&order='+order
    c.execute('UPDATE client_web_tickets SET consumed=1 WHERE digest=?',(r['digest'],))
    return u,target
