"""Email ownership checks and customer password recovery through configured TLS SMTP."""
import hashlib
import hmac
import os
import re
import secrets
import smtplib
import ssl
import time
from email.message import EmailMessage
from email.utils import formatdate, make_msgid

import account_vault
import integration_config
from operations import OpsError, txt

TTL = 600
INVALID_CODE = '验证码无效或已过期，请核对邮箱与用途，或重新获取'


def now():
    return int(time.time())


def email_value(value):
    if not isinstance(value, str) or len(value) > 254 or not re.fullmatch(
            r'[A-Za-z0-9._%+\-]{1,64}@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+', value.strip()):
        raise OpsError('请输入有效邮箱')
    return value.strip().lower()


def initialize(c):
    c.executescript('''
      CREATE TABLE IF NOT EXISTS email_auth_challenges(
        id TEXT PRIMARY KEY, email TEXT NOT NULL, purpose TEXT NOT NULL,
        code_hash TEXT NOT NULL, state TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0,
        password_snapshot TEXT NOT NULL, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL,
        request_key TEXT UNIQUE NOT NULL);
      CREATE INDEX IF NOT EXISTS email_auth_scope ON email_auth_challenges(email,purpose,created_at);
      CREATE TABLE IF NOT EXISTS verified_customer_emails(
        user_id TEXT PRIMARY KEY REFERENCES users(id), email TEXT NOT NULL, verified_at INTEGER NOT NULL);
    ''')


def readiness(config):
    section = config.get('auth_mail', {})
    if not isinstance(section, dict):
        return {'configured':False, 'enabled':False, 'missing':['auth_mail 格式']}
    missing = []
    for field in ('host', 'username', 'from_address', 'password_file'):
        if not isinstance(section.get(field), str) or not section[field].strip():
            missing.append(field)
    host = section.get('host', '')
    if host and (not isinstance(host, str) or not re.fullmatch(r'[a-zA-Z0-9.-]{1,253}', host)):
        missing.append('host 格式')
    if section.get('security') not in ('ssl', 'starttls'):
        missing.append('security（ssl / starttls）')
    if type(section.get('port')) is not int or section['port'] not in (465, 587):
        missing.append('port（465 / 587）')
    if type(section.get('daily_limit', 20)) is not int or not 1 <= section.get('daily_limit', 20) <= 10000:
        missing.append('daily_limit（1 至 10000）')
    for key in ('from_address',):
        if section.get(key):
            try:email_value(section[key])
            except OpsError:missing.append(key+' 格式')
    username=section.get('username','')
    if username and (not isinstance(username,str) or len(username)>254 or any(ch.isspace() or ord(ch)<32 for ch in username)):
        missing.append('username 格式')
    if isinstance(section.get('password_file'), str) and section['password_file']:
        try:
            password = integration_config.secret(section['password_file'])
            if not password or len(password)>1024 or '\r' in password or '\n' in password:
                missing.append('password_file（内容）')
        except (integration_config.ConfigError, OSError, UnicodeError):
            missing.append('password_file（文件或权限）')
    return {'configured':not missing, 'enabled':section.get('enabled') is True, 'missing':missing}


def public_options():
    try:
        config=integration_config.load()
        state=readiness(config)
        section=config.get('auth_mail',{})
        mode=section.get('registration_mode','default') if isinstance(section,dict) else None
    except integration_config.ConfigError:
        return {'registration_requires_code':True,'registration_available':False,'reset_available':False}
    if mode not in ('default','email_code','password'):
        return {'registration_requires_code':True,'registration_available':False,'reset_available':False}
    password_mode=mode=='password'
    required=not password_mode and (mode=='email_code' or state['enabled'] or os.environ.get('CHENGLU_PRODUCTION')=='1')
    available=state['enabled'] and state['configured']
    return {'registration_requires_code':required,
            'registration_available':available or not required, 'reset_available':available,
            'password_registration':password_mode}


def configuration():
    config=integration_config.load();state=readiness(config)
    if not state['enabled'] or not state['configured']:
        raise OpsError('邮件验证服务尚未配置完成，请联系商家',503)
    return config['auth_mail']


def send_code(config, email, code, purpose):
    message=EmailMessage()
    message['From']='澄路 <'+email_value(config['from_address'])+'>'
    message['To']=email
    message['Subject']='澄路 · '+('注册验证' if purpose=='register' else '客户账户密码重设')
    message['Date']=formatdate(localtime=False)
    message['Message-ID']=make_msgid(domain=config['from_address'].split('@')[-1])
    message.set_content('你的澄路验证码是：'+code+'\n\n'
        '有效期 10 分钟，仅用于'+('注册澄路客户账户' if purpose=='register' else '重设此邮箱对应的澄路客户账户密码')+'。\n'
        '不要向他人透露验证码。如非本人操作，请忽略。此邮件不涉及 AI 平台账号密码或会员充值。\n')
    context=ssl.create_default_context()
    password=integration_config.secret(config['password_file'])
    if config['security']=='ssl':
        smtp=smtplib.SMTP_SSL(config['host'],config['port'],timeout=10,context=context)
    else:
        smtp=smtplib.SMTP(config['host'],config['port'],timeout=10)
    try:
        if config['security']=='starttls':
            smtp.ehlo();smtp.starttls(context=context);smtp.ehlo()
        smtp.login(config['username'],password)
        if smtp.send_message(message,from_addr=config['from_address'],to_addrs=[email]):
            raise smtplib.SMTPException('Recipient rejected')
    finally:
        # QUIT failing after acceptance must not relabel an accepted code as failed.
        smtp.close()


def digest(key, ident, code):
    return hmac.new(key,(ident+':'+code).encode(),hashlib.sha256).hexdigest()


def snapshot(user):
    return hashlib.sha256(user['password'].encode()).hexdigest() if user and user['role']=='customer' else ''


def response(row):
    return {'challenge_id':row['id'],'expires_in':max(0,row['expires_at']-now()),
            'retry_after':max(0,row['created_at']+60-now()),
            'message':'验证码邮件已交给发信服务，请检查邮箱及垃圾邮件；实际送达以收件箱为准。'}


def request_code(connect, directory, data, handler):
    config=configuration();email=email_value(data.get('email'))
    purpose=txt(data,'purpose',20);request_key=txt(data,'request_key',80)
    if purpose not in ('register','reset'):raise OpsError('验证码用途无效')
    key=account_vault.read_key(directory)
    with connect() as c:
        c.execute('BEGIN IMMEDIATE')
        c.execute('DELETE FROM email_auth_challenges WHERE expires_at<?',(now()-86400,))
        old=c.execute('SELECT * FROM email_auth_challenges WHERE request_key=?',(request_key,)).fetchone()
        if old:
            if old['email']!=email or old['purpose']!=purpose:raise OpsError('验证码请求内容已变化',409)
            if old['state']=='sent' and old['expires_at']>now():return response(old)
            if old['state']=='sending':raise OpsError('邮件发送结果尚未确认，请稍后重试同一次请求',409)
            raise OpsError('这次验证码请求已结束，请重新获取',409)
        identity=hashlib.sha256(email.encode()).hexdigest()
        handler.limit(c,'mail-code:ip:'+handler.client_address[0],20,3600)
        handler.limit(c,'mail-code:minute:'+identity,1,60)
        handler.limit(c,'mail-code:hour:'+identity,5,3600)
        handler.limit(c,'mail-code:daily',config.get('daily_limit',20),86400)
        ident='EC'+secrets.token_hex(16);code=f'{secrets.randbelow(1000000):06d}';timestamp=now()
        user=c.execute('SELECT * FROM users WHERE email=?',(email,)).fetchone()
        c.execute('''INSERT INTO email_auth_challenges
          (id,email,purpose,code_hash,state,password_snapshot,created_at,expires_at,request_key)
          VALUES(?,?,?,?,?,?,?,?,?)''',
          (ident,email,purpose,digest(key,ident,code),'sending',snapshot(user),timestamp,timestamp+TTL,request_key))
    # No database write lock is held during network I/O. Send the same kind of
    # message regardless of account existence, so this endpoint cannot enumerate it.
    try:send_code(config,email,code,purpose)
    except Exception:
        with connect() as c:
            c.execute("UPDATE email_auth_challenges SET state='failed' WHERE id=? AND state='sending'",(ident,))
        raise OpsError('发信服务未确认接受邮件，请稍后重试；维护人员需检查发信配置',503)
    with connect() as c:
        c.execute('BEGIN IMMEDIATE')
        row=c.execute('SELECT * FROM email_auth_challenges WHERE id=?',(ident,)).fetchone()
        if row['state']!='sending' or row['expires_at']<=now():raise OpsError('验证码已失效，请重新获取',409)
        c.execute("UPDATE email_auth_challenges SET state='superseded' WHERE email=? AND purpose=? AND state='sent'",(email,purpose))
        c.execute("UPDATE email_auth_challenges SET state='sent' WHERE id=?",(ident,))
        return response(row)


def complete(connect, directory, data, handler, purpose, hash_password):
    configuration()
    email=email_value(data.get('email'));password=txt(data,'password',128)
    if len(password)<10:raise OpsError('密码至少 10 位')
    if not data.get('challenge_id'):raise OpsError('请先为当前邮箱获取验证码')
    ident=txt(data,'challenge_id',50);code=txt(data,'email_code',64)
    key=account_vault.read_key(directory)
    with connect() as c:
        handler.limit(c,'mail-verify:ip:'+handler.client_address[0],40,900)
    failure=None;result=None
    with connect() as c:
        c.execute('BEGIN IMMEDIATE')
        row=c.execute('SELECT * FROM email_auth_challenges WHERE id=?',(ident,)).fetchone()
        if not row or row['email']!=email or row['purpose']!=purpose or row['state']!='sent' or row['expires_at']<=now():
            failure=OpsError(INVALID_CODE)
        elif not re.fullmatch(r'[0-9]{6}',code) or not hmac.compare_digest(row['code_hash'],digest(key,ident,code)):
            c.execute("UPDATE email_auth_challenges SET attempts=attempts+1,state=CASE WHEN attempts>=4 THEN 'failed' ELSE state END WHERE id=?",(ident,))
            failure=OpsError(INVALID_CODE)
        else:
            user=c.execute('SELECT * FROM users WHERE email=?',(email,)).fetchone()
            if purpose=='register' and user:
                c.execute("UPDATE email_auth_challenges SET state='consumed' WHERE id=?",(ident,))
                failure=OpsError('此邮箱已注册，请登录或重设密码',409)
            elif purpose=='reset' and (not user or not snapshot(user) or not hmac.compare_digest(row['password_snapshot'],snapshot(user))):
                c.execute("UPDATE email_auth_challenges SET state='consumed' WHERE id=?",(ident,))
                failure=OpsError(INVALID_CODE)
            else:
                if purpose=='register':
                    uid='u_'+secrets.token_hex(12)
                    c.execute('INSERT INTO users VALUES(?,?,?,?,?)',(uid,email,hash_password(password),'customer',now()))
                    user=c.execute('SELECT * FROM users WHERE id=?',(uid,)).fetchone()
                else:
                    c.execute('UPDATE users SET password=? WHERE id=?',(hash_password(password),user['id']))
                    c.execute('DELETE FROM sessions WHERE user_id=?',(user['id'],))
                c.execute("UPDATE email_auth_challenges SET state='consumed' WHERE email=? AND state IN ('sent','sending')",(email,))
                c.execute('INSERT OR REPLACE INTO verified_customer_emails VALUES(?,?,?)',(user['id'],email,now()))
                handler.event_audit(c,user,'email_verified_register' if purpose=='register' else 'email_password_reset',user['id'])
                result=handler.new_session(c,user) if purpose=='register' else {'ok':True}
    # Invalid-attempt counts and terminal states must commit even when the API
    # returns an error. Raising inside the transaction would roll them back.
    if failure:raise failure
    return result
