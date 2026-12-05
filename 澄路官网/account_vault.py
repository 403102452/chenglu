"""Encrypted delivery credentials, scoped to the assigned customer's live entitlement."""
import base64,hashlib,json,os,secrets,stat,tempfile,threading,time
from pathlib import Path
from urllib.parse import urlsplit
from operations import OpsError
import pickup

KEY_NAME='account-vault.key'
_grants={};_lock=threading.RLock()

def key_file(directory):return Path(directory)/KEY_NAME

def read_key(directory):
    path=key_file(directory)
    try:
        fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
        with os.fdopen(fd,'rb') as stream:
            mode=os.fstat(stream.fileno()).st_mode
            if not stat.S_ISREG(mode) or mode&0o077:raise OpsError('交付密钥文件权限不正确，请联系维护人员',503)
            key=stream.read(33)
        if len(key)!=32:raise OpsError('交付密钥文件无效，请勿重新生成覆盖',503)
        return key
    except OSError:raise OpsError('交付密钥无法读取，请从受保护备份恢复',503)

def key_id(key):return hashlib.sha256(key).hexdigest()[:32]

def initialize(c,directory):
    c.execute('''CREATE TABLE IF NOT EXISTS account_credentials(
      account_id TEXT PRIMARY KEY REFERENCES account_inventory(id),encrypted TEXT NOT NULL,
      key_id TEXT NOT NULL,version INTEGER NOT NULL,updated_at INTEGER NOT NULL,last_viewed_at INTEGER,customer_ready INTEGER NOT NULL DEFAULT 0)''')
    if 'customer_ready' not in {r[1] for r in c.execute('PRAGMA table_info(account_credentials)')}:
        c.execute('ALTER TABLE account_credentials ADD COLUMN customer_ready INTEGER NOT NULL DEFAULT 1')
    if 'email_login' not in {r[1] for r in c.execute('PRAGMA table_info(account_credentials)')}:
        c.execute('ALTER TABLE account_credentials ADD COLUMN email_login INTEGER NOT NULL DEFAULT 0')
    if 'client_login' not in {r[1] for r in c.execute('PRAGMA table_info(account_credentials)')}:
        c.execute('ALTER TABLE account_credentials ADD COLUMN client_login INTEGER NOT NULL DEFAULT 0')
    # Historical password-only records are retained but no longer count as one-click delivery.
    c.execute("UPDATE account_credentials SET customer_ready=CASE WHEN client_login=1 AND account_id IN (SELECT id FROM account_inventory WHERE product_id='claude') THEN 1 ELSE 0 END")
    path=key_file(directory)
    if not path.exists():
        if c.execute('SELECT 1 FROM account_credentials LIMIT 1').fetchone() or (c.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='client_licenses'").fetchone() and c.execute('SELECT 1 FROM client_licenses LIMIT 1').fetchone()):raise OpsError('存在加密交付记录但密钥缺失，需恢复原密钥',503)
        fd,temp=tempfile.mkstemp(prefix='.vault-key-',dir=directory)
        try:
            with os.fdopen(fd,'wb') as stream:stream.write(secrets.token_bytes(32));stream.flush();os.fsync(stream.fileno())
            try:os.link(temp,path)
            except FileExistsError:pass
        finally:Path(temp).unlink(missing_ok=True)
    key=read_key(directory)
    if c.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='client_licenses'").fetchone() and c.execute("SELECT 1 FROM client_licenses WHERE key_id!=? LIMIT 1",(key_id(key),)).fetchone():raise OpsError("授权记录与密钥不匹配，请恢复配套密钥",503)
    if c.execute('SELECT 1 FROM account_credentials WHERE key_id!=? LIMIT 1',(key_id(key),)).fetchone():raise OpsError('交付密钥与数据库不匹配，请恢复配套密钥',503)

def metadata(c,ident):
    row=c.execute('SELECT v.version,v.updated_at,v.last_viewed_at,v.customer_ready,v.email_login,v.client_login,a.product_id,a.email FROM account_credentials v JOIN account_inventory a ON a.id=v.account_id WHERE v.account_id=?',(ident,)).fetchone()
    if not row:return None
    result=dict(row)
    import account_login
    try:account_login.require_configuration(result,result);result['customer_ready']=1
    except OpsError:result['customer_ready']=0
    result.pop('product_id');result.pop('email')
    return result

def aad(account,version):return ('chenglu-account-v1:'+account['id']+':'+account['email']+':'+str(version)).encode()

def save(c,user,data,directory,h):
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    account=c.execute('SELECT * FROM account_inventory WHERE id=?',(data.get('id'),)).fetchone()
    if not account:raise OpsError('账号不存在',404)
    if account['status'] not in ('registered_pending_subscription','ready','assigned'):raise OpsError('请先完成平台注册，再准备交付资料',409)
    old=metadata(c,account['id']);version=old['version'] if old else 0
    if type(data.get('version')) is not int or data['version']!=version:raise OpsError('交付资料已变化，请刷新后重试',409)
    values={}
    for name,limit in [('platform_password',512),('mailbox_password',512),('instructions',2000),('session_key',4096),('pickup_url',2048)]:
        value=data.get(name,'')
        if not isinstance(value,str) or len(value)>limit or '\x00' in value:raise OpsError('交付资料格式或长度不正确')
        values[name]=value
    if type(data.get('email_login',False)) is not bool:raise OpsError('邮件登录配置格式不正确')
    values['email_login']=data.get('email_login',False)
    if values['email_login']:
        import customer_login_mail
        customer_login_mail.settings(account)
    if type(data.get('client_login',False)) is not bool:raise OpsError('自动登录配置格式不正确')
    values['client_login']=data.get('client_login',False)
    if values['client_login']:
        import account_login
        account_login.prepared(account,values)
    if not values['email_login'] and not any(values[k] for k in ('platform_password','mailbox_password','session_key','pickup_url')):raise OpsError('请至少提供一项账号凭据或启用已验收的邮件登录')
    if any(ch.isspace() for ch in values['session_key']):raise OpsError('会话凭据不能包含空白字符')
    if values['pickup_url']:
        try:
            url=urlsplit(values['pickup_url'])
            valid=url.scheme=='https' and url.hostname and '.' in url.hostname and not url.username and not url.password and url.port in (None,443) and not url.fragment and not any(ch.isspace() for ch in values['pickup_url'])
        except ValueError:valid=False
        if not valid:raise OpsError('取件链接必须是无用户信息的完整 HTTPS 地址')
    if data.get('confirmed') is not True:raise OpsError('请确认这些资料属于当前账号并已实际验证')
    try:from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    except ImportError:raise OpsError('加密组件尚未安装，请联系维护人员',503)
    key=read_key(directory);nonce=secrets.token_bytes(12);version+=1
    encrypted=base64.b64encode(nonce+AESGCM(key).encrypt(nonce,json.dumps(values,ensure_ascii=False).encode(),aad(account,version))).decode()
    c.execute('INSERT INTO account_credentials(account_id,encrypted,key_id,version,updated_at,last_viewed_at,customer_ready) VALUES(?,?,?,?,?,NULL,?) ON CONFLICT(account_id) DO UPDATE SET encrypted=excluded.encrypted,key_id=excluded.key_id,version=excluded.version,updated_at=excluded.updated_at,last_viewed_at=NULL,customer_ready=excluded.customer_ready',(account['id'],encrypted,key_id(key),version,int(time.time()),int(values['client_login'])))
    c.execute('UPDATE account_credentials SET email_login=?,customer_ready=? WHERE account_id=?',(int(values['email_login']),int(values['client_login']),account['id']))
    c.execute('UPDATE account_credentials SET client_login=? WHERE account_id=?',(int(values['client_login']),account['id']))
    h.event_audit(c,user,'account_credentials_saved',account['id'])
    return {'credentials':metadata(c,account['id'])}

def _cleanup():
    deadline=time.monotonic()
    for ident in [k for k,v in _grants.items() if v['deadline']<=deadline]:_grants.pop(ident,None)

def stored_values(c,account,directory):
    row=c.execute('SELECT * FROM account_credentials WHERE account_id=?',(account['id'],)).fetchone()
    if not row:raise OpsError('商家尚未准备登录资料，请联系售后',409)
    key=read_key(directory)
    if row['key_id']!=key_id(key):raise OpsError('交付资料密钥不匹配',503)
    try:
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        raw=base64.b64decode(row['encrypted'],validate=True)
        values=json.loads(AESGCM(key).decrypt(raw[:12],raw[12:],aad(account,row['version'])))
    except Exception:raise OpsError('交付资料无法解密，请联系维护人员核对备份',503)
    return row,values

def check_deliverable(c,ident,directory):
    account=c.execute('SELECT * FROM account_inventory WHERE id=?',(ident,)).fetchone()
    if not account:raise OpsError('账号不存在',409)
    _,values=stored_values(c,account,directory)
    import account_login
    account_login.prepared(account,values)

def reveal(c,user,ident,directory,h,internal=False):
    if internal:
        if user['role']!='admin':raise OpsError('需要管理员权限',403)
        account=c.execute('SELECT * FROM account_inventory WHERE id=?',(ident,)).fetchone()
        if not account:raise OpsError('账号不存在',404)
    else:account=pickup.entitled(c,user,ident)
    row,values=stored_values(c,account,directory)
    if not internal:
        if values.get('client_login'):raise OpsError('此账号通过客户端一键登录，无需领取登录资料',409)
        values={k:values.get(k,'') for k in ('platform_password','mailbox_password','instructions','email_login')}
        if not values['platform_password'] and not values['mailbox_password']:
            if not values['email_login']:raise OpsError('商家尚未准备可交付的登录资料，请联系售后',409)
            import customer_login_mail
            customer_login_mail.settings(account)
    stamp=int(time.time());expires=stamp+60 if internal else min(stamp+60,account['expires_at'])
    token=secrets.token_urlsafe(32)
    with _lock:
        _cleanup()
        for k in [k for k,v in _grants.items() if v['session']==user['token_hash']]:_grants.pop(k,None)
        if len(_grants)>=10000:raise OpsError('当前查看请求过多，请稍后重试',429)
        _grants[hashlib.sha256(token.encode()).hexdigest()]={'user':user['id'],'session':user['token_hash'],'account':ident,'version':row['version'],'order':account['order_id'],'deadline':time.monotonic()+expires-stamp,'expires':expires,'internal':internal}
    c.execute('UPDATE account_credentials SET last_viewed_at=? WHERE account_id=?',(stamp,ident));h.event_audit(c,user,'account_credentials_viewed',ident)
    return dict(values,account_id=ident,email=account['email'],view_token=token,server_time=stamp,view_expires_at=expires)

def status(c,user,token,hide=False):
    if not isinstance(token,str) or not 20<=len(token)<=100:raise OpsError('查看凭据无效',403)
    hashed=hashlib.sha256(token.encode()).hexdigest()
    with _lock:
        _cleanup();grant=_grants.get(hashed)
        if not grant or grant['user']!=user['id'] or grant['session']!=user['token_hash']:raise OpsError('查看已失效，请重新确认身份',403)
        if hide:_grants.pop(hashed,None);return {'ok':True}
        try:
            if grant.get('internal'):
                if user['role']!='admin':raise OpsError('需要管理员权限',403)
                account=c.execute('SELECT * FROM account_inventory WHERE id=?',(grant['account'],)).fetchone()
                if not account:raise OpsError('账号不存在',404)
            else:account=pickup.entitled(c,user,grant['account'])
            record=metadata(c,grant['account'])
            if not record or record['version']!=grant['version'] or account['order_id']!=grant['order'] or grant['expires']<=int(time.time()):raise OpsError('账号或交付资料已变化，请重新确认',403)
        except OpsError:_grants.pop(hashed,None);raise
        return {'valid':True,'view_expires_at':grant['expires']}
