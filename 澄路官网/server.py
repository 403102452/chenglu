#!/usr/bin/env python3
"""澄路本地销售系统。Python 标准库 + SQLite；默认仅监听回环地址。"""
import argparse, datetime, hashlib, hmac, http.cookies, json, os, re, secrets, signal, sqlite3, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parent
import sys
sys.path.insert(0, str(ROOT))
import operations
import claude_refunds
import claude_coverage
import operations_dashboard
import registration
import supply_automation
import customer_login_mail
import account_login
import pickup
import mailbox_jobs
import mail_diagnostics
import account_vault
import payments
import integration_config
import storefront_checkout
import storefront_admin
import runtime_config
import email_auth
import client_login
import customer_assignments
import client_authority
import ingress_authority
import client_reputation
import free_ip_screening
import service_lifecycle
DATA = Path(os.environ.get('CHENGLU_DATA_DIR', ROOT / '.data'))
DB = DATA / 'chenglu.sqlite3'
PRODUCTS = [('claude','Claude','Anthropic','写作、分析与代码协作','思考与表达'),('gpt','GPT','OpenAI · ChatGPT','综合对话、内容创作与日常办公','通用 AI'),('antigravity','Antigravity','Google','智能体辅助开发与项目协作','智能体开发'),('muse','Muse','Meta · muse.ai','个人事务、日程与任务执行','个人 AI 助手')]
STATUSES = ['pending_review','quoted','awaiting_payment','payment_review','paid','delivering','delivered','completed','cancelled','refund_requested','refunded']
class Problem(Exception):
    def __init__(self, message, code=400): self.message, self.code = message, code

def connect():
    c = sqlite3.connect(DB, timeout=10)
    c.row_factory = sqlite3.Row
    c.execute('PRAGMA foreign_keys=ON')
    return c

def now(): return int(time.time())
def uid(prefix): return prefix + secrets.token_hex(8)
def encode(value): return json.dumps(value, ensure_ascii=False)
def password_hash(password, salt=None):
    salt = salt or secrets.token_hex(16)
    return salt + ':' + hashlib.pbkdf2_hmac('sha256', password.encode(), salt.encode(), 300000).hex()
def check_password(password, stored):
    if stored.startswith('scrypt$'):
        try:
            salt,expected=stored[7:].split(':')
            if not re.fullmatch('[a-f0-9]{32}',salt) or not re.fullmatch('[a-f0-9]{128}',expected):return False
            from cryptography.hazmat.primitives.kdf.scrypt import Scrypt
            actual=Scrypt(salt=salt.encode(),length=64,n=16384,r=8,p=1).derive(password.encode()).hex()
            return hmac.compare_digest(actual,expected)
        except (ValueError,TypeError):return False
    return hmac.compare_digest(password_hash(password, stored.split(':')[0]), stored)
def text_value(data, key, maxlen=2000, required=False):
    value = data.get(key, '')
    if not isinstance(value,str): raise Problem(key + ' 必须是文本')
    value = value.strip()
    if len(value)>maxlen: raise Problem(key + ' 内容过长')
    if required and not value: raise Problem('请填写 ' + key)
    return value

def initialize():
    DATA.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(DATA,0o700)
    with connect() as c:
        c.executescript('''
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS users(id TEXT PRIMARY KEY,email TEXT UNIQUE NOT NULL,password TEXT NOT NULL,role TEXT NOT NULL DEFAULT 'customer',created_at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS sessions(token_hash TEXT PRIMARY KEY,user_id TEXT REFERENCES users(id),csrf TEXT NOT NULL,expires_at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS products(id TEXT PRIMARY KEY,name TEXT NOT NULL,brand TEXT NOT NULL,description TEXT NOT NULL,tag TEXT NOT NULL,active INTEGER NOT NULL DEFAULT 1);
        CREATE TABLE IF NOT EXISTS orders(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),products TEXT NOT NULL,notes TEXT NOT NULL,status TEXT NOT NULL,amount_cents INTEGER,plan TEXT NOT NULL DEFAULT '',payment_info TEXT NOT NULL DEFAULT '',quote_expires INTEGER,payment_reference TEXT NOT NULL DEFAULT '',delivery TEXT NOT NULL DEFAULT '',renewal_of TEXT,refund_reason TEXT NOT NULL DEFAULT '',refund_from TEXT,refund_reference TEXT NOT NULL DEFAULT '',created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL,version INTEGER NOT NULL DEFAULT 1);
        CREATE TABLE IF NOT EXISTS order_events(id INTEGER PRIMARY KEY AUTOINCREMENT,order_id TEXT NOT NULL REFERENCES orders(id),actor_id TEXT NOT NULL REFERENCES users(id),action TEXT NOT NULL,note TEXT NOT NULL,created_at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS tickets(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),order_id TEXT REFERENCES orders(id),subject TEXT NOT NULL,status TEXT NOT NULL,created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS messages(id INTEGER PRIMARY KEY AUTOINCREMENT,ticket_id TEXT NOT NULL REFERENCES tickets(id),user_id TEXT NOT NULL REFERENCES users(id),body TEXT NOT NULL,created_at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS audit(id INTEGER PRIMARY KEY AUTOINCREMENT,actor_id TEXT,action TEXT NOT NULL,target TEXT NOT NULL,created_at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS rate_limits(key TEXT PRIMARY KEY,count INTEGER NOT NULL,reset_at INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS idempotency(user_id TEXT NOT NULL,request_key TEXT NOT NULL,order_id TEXT NOT NULL,PRIMARY KEY(user_id,request_key));
        ''')
        storefront_checkout.initialize(c)
        storefront_admin.initialize(c)
        operations.initialize(c)
        registration.initialize(c)
        supply_automation.initialize(c)
        payments.initialize(c)
        mailbox_jobs.initialize(c)
        account_vault.initialize(c,DB.parent)
        email_auth.initialize(c)
        account_login.initialize(c)
        client_authority.initialize(c)
        service_lifecycle.initialize(c)
        ingress_authority.initialize(c)
        client_login.initialize(c)
        customer_assignments.initialize(c)
        claude_coverage.initialize(c)
        c.executemany('INSERT OR IGNORE INTO products(id,name,brand,description,tag) VALUES(?,?,?,?,?)',PRODUCTS)
        for key,value in [('contactUrl',''),('contactLabel','联系澄路'),('macDownloadUrl',''),('windowsDownloadUrl',''),('clientVersion','0.1.0')]: c.execute('INSERT OR IGNORE INTO settings VALUES(?,?)',(key,value))
    os.chmod(DB,0o600)

def bootstrap_admin():
    with connect() as c:
        if c.execute("SELECT 1 FROM users WHERE role='admin'").fetchone(): return
        password = secrets.token_urlsafe(18)
        c.execute('INSERT INTO users VALUES(?,?,?,?,?)',(uid('u_'),'admin@chenglu.local',password_hash(password),'admin',now()))
        path = DATA / '首次管理员登录.txt'
        fd=os.open(path,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        with os.fdopen(fd,'w') as f: f.write('仅用于本机开发验收，请勿发布此文件。\n后台：http://127.0.0.1:4178/admin.html\n账号：admin@chenglu.local\n密码：'+password+'\n登录后请在账号设置中修改密码，随后删除此文件。\n')

def audit(c,user,action,target): c.execute('INSERT INTO audit(actor_id,action,target,created_at) VALUES(?,?,?,?)',(user['id'],action,target,now()))
def order_dict(c,row):
    out=dict(row);out['products']=json.loads(out['products'])
    wallet_payment=c.execute("SELECT 1 FROM wallet_ledger WHERE user_id=? AND kind='purchase' AND reference=?",(row['user_id'],row['id'])).fetchone()
    out['payment_source']='wallet' if wallet_payment else 'external' if row['status'] in ('paid','delivering','delivered','completed','refund_requested','refunded') else None
    out.update(service_lifecycle.detail(c,row['id']))
    out['network_terms']=ingress_authority.get_terms(c,row['id'])
    out['network_ingress']=[ingress_authority.safe(r)|{'quotaNotices':ingress_authority.network_notices.history(c,r['id'])} for r in c.execute('SELECT j.* FROM ingress_jobs j JOIN client_licenses l ON l.id=j.license_id WHERE l.order_id=? ORDER BY j.created DESC',(row['id'],))]
    out['claude_refund_claims']=claude_refunds.listing(c,row['id'])
    out['claude_coverages']=claude_coverage.order_history(c,row['id'])
    out['account_delivery']=operations.delivery_readiness(c,row)
    out['quote_history']=[dict(q) for q in c.execute('SELECT version,amount_cents,plan,payment_info,created_at FROM quote_history WHERE order_id=? ORDER BY id',(out['id'],))]
    out['events']=[dict(e) for e in c.execute('SELECT e.action,e.note,e.created_at,u.role FROM order_events e JOIN users u ON u.id=e.actor_id WHERE order_id=? ORDER BY e.id',(out['id'],))]
    return out

def user_public(row): return {k:row[k] for k in ('id','email','role')}

class Handler(BaseHTTPRequestHandler):
    server_version='Chenglu'
    def setup(self):
        super().setup();self.connection.settimeout(30)
    def log_message(self, fmt, *args): pass  # 不把请求、个人信息或密钥写入访问日志
    def send_json(self, value, code=200, cookie=None):
        payload=encode(value).encode()
        self.send_response(code);self.send_header('Content-Type','application/json; charset=utf-8');self.send_header('Cache-Control','no-store')
        self.security_headers()
        if cookie:self.send_header('Set-Cookie',cookie)
        self.send_header('Content-Length',str(len(payload)));self.end_headers();self.wfile.write(payload)
    def security_headers(self):
        self.send_header('X-Content-Type-Options','nosniff');self.send_header('Referrer-Policy','same-origin');self.send_header('X-Frame-Options','DENY')
        self.send_header('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'; form-action 'self'")
    def body(self):
        if 'application/json' not in self.headers.get('Content-Type',''):raise Problem('仅接受 JSON 请求',415)
        try: length=int(self.headers.get('Content-Length','0'))
        except ValueError:raise Problem('无效请求')
        if not 0<length<=32768:raise Problem('请求大小超出限制',413)
        try:value=json.loads(self.rfile.read(length))
        except (ValueError,UnicodeError):raise Problem('JSON 格式错误')
        if not isinstance(value,dict):raise Problem('请求必须为对象')
        return value
    def session(self,c,required=True):
        cookie=http.cookies.SimpleCookie()
        try:cookie.load(self.headers.get('Cookie',''));token=cookie['chenglu_session'].value if 'chenglu_session' in cookie else ''
        except http.cookies.CookieError:token=''
        row=c.execute('SELECT u.*,s.csrf,s.token_hash FROM sessions s JOIN users u ON u.id=s.user_id WHERE token_hash=? AND expires_at>?',(hashlib.sha256(token.encode()).hexdigest(),now())).fetchone()
        if required and not row:raise Problem('请先登录',401)
        return row
    def guard(self,c,admin=False):
        user=self.session(c)
        if admin and user['role']!='admin':raise Problem('需要管理员权限',403)
        if self.command!='GET' and not hmac.compare_digest(self.headers.get('X-CSRF-Token',''),user['csrf']):raise Problem('页面会话已变化，请刷新后重试',403)
        return user
    def origin_check(self):
        host=self.headers.get('Host','')
        if host not in self.server.allowed_hosts:raise Problem('不允许的访问域名',403)
        origin=self.headers.get('Origin')
        allowed_origins=('https://'+host,) if os.environ.get('CHENGLU_PRODUCTION')=='1' else ('http://'+host,'https://'+host)
        if origin and origin not in allowed_origins:raise Problem('不允许跨站请求',403)
        # External links may navigate to a public page. This exception is only
        # for top-level HTML GETs, never API requests, frames or mutations.
        public_navigation=(self.command=='GET'
            and urlparse(self.path).path in {'/','/index.html','/admin.html','/account.html','/client-login.html'}
            and self.headers.get('Sec-Fetch-Mode')=='navigate'
            and self.headers.get('Sec-Fetch-Dest')=='document')
        if self.headers.get('Sec-Fetch-Site')=='cross-site' and not public_navigation:raise Problem('不允许跨站请求',403)
    def limit(self,c,key,maximum=15,period=900):
        t=now();row=c.execute('SELECT * FROM rate_limits WHERE key=?',(key,)).fetchone()
        if row and row['reset_at']>t:
            if row['count']>=maximum:raise Problem('操作过于频繁，请稍后再试',429)
            c.execute('UPDATE rate_limits SET count=count+1 WHERE key=?',(key,))
        else:c.execute('INSERT OR REPLACE INTO rate_limits VALUES(?,?,?)',(key,1,t+period))
    def new_session(self,c,user):
        token=secrets.token_urlsafe(32);csrf=secrets.token_urlsafe(24)
        c.execute('DELETE FROM sessions WHERE expires_at<?',(now(),))
        c.execute('INSERT INTO sessions VALUES(?,?,?,?)',(hashlib.sha256(token.encode()).hexdigest(),user['id'],csrf,now()+86400))
        secure='; Secure' if os.environ.get('CHENGLU_SECURE_COOKIE')=='1' else ''
        return {'user':user_public(user),'csrf':csrf},'chenglu_session='+token+'; HttpOnly; SameSite=Strict; Path=/; Max-Age=86400'+secure
    def do_GET(self):
        try:
            self.origin_check()
            path=urlparse(self.path).path
            if path=='/catalog.json':
                with connect() as c:self.send_json(storefront_admin.catalog(c,True))
                return
            if path=='/healthz':
                try:
                    with connect() as c:c.execute('SELECT value FROM settings LIMIT 1').fetchone()
                    account_vault.read_key(DB.parent)
                    worker=getattr(self.server,'mailbox_worker',None)
                    ok=bool(worker and worker.thread and worker.thread.is_alive())
                except Exception:ok=False
                self.send_json({'ok':ok},200 if ok else 503);return
            image_match=re.fullmatch('/api/payments/(P[a-f0-9]{24})/qr',path)
            manual_match=re.fullmatch('/api/payments/manual/(wechat|alipay)',path)
            if image_match or manual_match:
                with connect() as c:
                    user=self.guard(c)
                    if image_match:
                        row=c.execute('SELECT * FROM payment_intents WHERE id=? AND user_id=?',(image_match.group(1),user['id'])).fetchone()
                        if not row:raise Problem('充值单不存在',404)
                        payload=payments.qr_png(row)
                    else:
                        section=integration_config.load().get('manual_payment',{});filename=section.get(manual_match.group(1)+'_qr_file','')
                        if not filename:raise Problem('尚未配置收款码',404)
                        target=Path(filename).expanduser();target=target if target.is_absolute() else ROOT/target
                        if target.suffix.lower()!='.png' or not target.is_file() or target.stat().st_size>2*1024*1024:raise Problem('收款码需要为 2 MB 以内的 PNG 图片')
                        payload=target.read_bytes()
                        if not payload.startswith(b'\x89PNG\r\n\x1a\n'):raise Problem('收款码图片格式错误')
                self.send_response(200);self.security_headers();self.send_header('Content-Type','image/png');self.send_header('Cache-Control','no-store');self.send_header('Content-Length',str(len(payload)));self.end_headers();self.wfile.write(payload);return
            if path.startswith('/api/'):
                with connect() as c:result=self.get_api(c,path)
                self.send_json(result);return
            name='index.html' if path=='/' else path.lstrip('/')
            allowed={'client-login.html','client-login.js','index.html','shared.js','storefront.js','catalog.json','portal-shop.js','style.css','app.js','config.js','icon.svg','account.html','admin.html','portal.css','portal.js','store.js','ops-ui.js','integrations-ui.js','account-access.js','mailbox-jobs-ui.js','credentials-ui.js','procurement-ui.js','auth-mail-ui.js','client-authority-ui.js','ingress-ui.js','service-lifecycle-ui.js','claude-refunds-ui.js','coverage-admin-ui.js','storefront-admin-ui.js','portal-sync.js','registration-results-ui.js','supply-automation-ui.js','account-login-admin.js','customer-assignments-ui.js'}
            if name not in allowed:raise Problem('页面不存在',404)
            target=ROOT/'dist'/name
            if not target.exists():raise Problem('页面不存在',404)
            payload=target.read_bytes();ext=target.suffix
            mime={'.json':'application/json; charset=utf-8','.html':'text/html; charset=utf-8','.js':'text/javascript; charset=utf-8','.css':'text/css; charset=utf-8','.svg':'image/svg+xml'}[ext]
            self.send_response(200);self.security_headers();self.send_header('Cache-Control','no-cache');self.send_header('Content-Type',mime);self.send_header('Content-Length',str(len(payload)));self.end_headers();self.wfile.write(payload)
        except (Problem, operations.OpsError) as e:self.send_json({'error':e.message},e.code)
        except integration_config.ConfigError as e:self.send_json({'error':str(e)},503)
        except Exception:self.send_json({'error':'服务器暂时无法处理请求'},500)
    def do_POST(self):
        try:
            self.origin_check();path=urlparse(self.path).path
            if path in ('/api/payments/notify/wechat','/api/payments/notify/alipay'):
                try:length=int(self.headers.get('Content-Length','0'))
                except ValueError:raise Problem('无效请求')
                if not 0<length<=131072:raise Problem('请求大小超出限制',413)
                name=path.rsplit('/',1)[-1];raw=self.rfile.read(length);provider=payments.provider(name)
                event=provider.notification(self.headers,raw)
                with connect() as c:
                    c.execute('BEGIN IMMEDIATE');payments.settle(c,name,event,provider)
                if name=='wechat':self.send_json({'code':'SUCCESS','message':'成功'})
                else:
                    payload=b'success';self.send_response(200);self.security_headers();self.send_header('Content-Type','text/plain; charset=utf-8');self.send_header('Content-Length',str(len(payload)));self.end_headers();self.wfile.write(payload)
                return
            data=self.body();cookie=None
            if path=='/api/client/web-login/consume':
                with connect() as c:
                    c.execute('BEGIN IMMEDIATE');user,target=client_login.web_consume(c,data);_,cookie=self.new_session(c,user)
                self.send_json({'data':{'target':target}},cookie=cookie);return
            if path=='/api/client/device/ai-accounts/login/poll':
                if self.headers.get('Origin') is not None:raise Problem('设备接口不接受浏览器来源请求',403)
                result=client_login.poll(connect,self.headers.get('Authorization','').removeprefix('Bearer '),data)
                self.send_json({'data':result});return
            if path in ('/api/client/device/reputation','/api/client/device/screening-reputation'):
                screening=path.endswith('/screening-reputation')
                if self.headers.get('Origin') is not None:raise Problem('设备接口不接受浏览器来源请求',403)
                bearer=self.headers.get('Authorization','').removeprefix('Bearer ')
                with connect() as c:
                    self.limit(c,'client-ipqs:'+hashlib.sha256(bearer.encode()).hexdigest(),12,60)
                with connect() as c:scope=client_authority.reputation_scope(c,bearer,data,DB.parent,screening=screening)
                evidence=client_reputation.lookup(data['ip'])
                with connect() as c:
                    c.execute('BEGIN IMMEDIATE')
                    if client_authority.reputation_scope(c,bearer,data,DB.parent,screening=screening)!=scope:raise Problem('授权或出口已变化，请重新检测',409)
                    result=client_authority.device_api(c,bearer,'screening-reputation' if screening else 'reputation',data,DB.parent,evidence)
                self.send_json({'data':result});return
            if path.startswith('/api/client/device/coverage/'):
                if self.headers.get('Origin') is not None:raise Problem('设备接口不接受浏览器来源请求',403)
                bearer=self.headers.get('Authorization','').removeprefix('Bearer ')
                try:
                    with connect() as c:d,_,_=client_login.auth(c,bearer)
                except operations.OpsError:
                    with connect() as c:self.limit(c,'client-device:'+self.client_address[0],120,60)
                    raise
                # Valid devices sharing a fixed exit do not consume each other's
                # sample budget. Authentication is repeated in the write transaction.
                with connect() as c:self.limit(c,'client-coverage:'+d['id'],120,60)
                with connect() as c:
                    c.execute('BEGIN IMMEDIATE')
                    result=claude_coverage.device_api(c,bearer,path.removeprefix('/api/client/device/coverage/'),data,DB.parent)
                self.send_json({'data':result});return
            if path.startswith('/api/client/device/') or path=='/api/client/activate':
                if self.headers.get('Origin') is not None:raise Problem('设备接口不接受浏览器来源请求',403)
                # Commit rate accounting even when activation/authentication fails.
                with connect() as c:self.limit(c,'client-device:'+self.client_address[0],120,60)
                with connect() as c:
                    c.execute('BEGIN IMMEDIATE')
                    if path=='/api/client/activate':result=client_authority.activate(c,data,DB.parent)
                    elif path=='/api/client/device/ai-accounts/login/start':result=client_login.start(c,self.headers.get('Authorization','').removeprefix('Bearer '),data)
                    elif path=='/api/client/device/ai-accounts/launch':result=account_login.start_device(c,self.headers.get('Authorization','').removeprefix('Bearer '),data,DB.parent,self)
                    elif path=='/api/client/device/ai-accounts/login/cancel':result=client_login.cancel(c,self.headers.get('Authorization','').removeprefix('Bearer '),data)
                    elif path=='/api/client/device/web-login':result=client_login.web_start(c,self.headers.get('Authorization','').removeprefix('Bearer '),data,runtime_config.client_portal_origin(self.headers['Host']))
                    else:result=client_authority.device_api(c,self.headers.get('Authorization','').removeprefix('Bearer '),path.removeprefix('/api/client/device/'),data,DB.parent)
                self.send_json({'data':result});return
            if path=='/api/client/licenses/reveal':
                with connect() as c:
                    user=dict(self.guard(c));self.limit(c,'client-code:'+user['id'],8,900)
                if not check_password(text_value(data,'password',128,True),user['password']):raise Problem('当前澄路账户密码不正确',403)
                with connect() as c:
                    user=self.guard(c);result=client_authority.reveal(c,user,data,DB.parent)
                    audit(c,user,'client_code_viewed',data.get('id',''))
                self.send_json(result);return
            if path=='/api/auth/code':
                self.send_json(email_auth.request_code(connect,DB.parent,data,self));return
            if path=='/api/auth/reset' or (path=='/api/register' and email_auth.public_options()['registration_requires_code']):
                result=email_auth.complete(connect,DB.parent,data,self,'reset' if path.endswith('/reset') else 'register',password_hash)
                if isinstance(result,tuple):result,cookie=result
                self.send_json(result,cookie=cookie);return
            if path=='/api/admin/supply/complete' or path in ('/api/admin/accounts/credentials','/api/admin/accounts/credentials/view','/api/ops/accounts/credentials') or (path=='/api/admin/registration/import' and registration.has_credentials(data)):
                with connect() as c:
                    user=dict(self.guard(c,path.startswith('/api/admin/')))
                    self.limit(c,'vault-auth:'+user['id'],10,60)
                if not check_password(text_value(data,'password',128,True),user['password']):raise Problem('当前澄路账户密码不正确',403)
                with connect() as c:
                    c.execute('BEGIN IMMEDIATE');user=self.guard(c,path.startswith('/api/admin/'))
                    if path=='/api/admin/supply/complete':result=supply_automation.complete(c,user,data,self,DB.parent)
                    elif path=='/api/admin/registration/import':result=registration.import_results(c,user,data,self,DB.parent)
                    elif path=='/api/admin/accounts/credentials':result=account_vault.save(c,user,data,DB.parent,self)
                    else:result=account_vault.reveal(c,user,text_value(data,'id',40,True),DB.parent,self,path=='/api/admin/accounts/credentials/view')
                self.send_json(result);return
            if path.startswith('/api/ops/accounts/login-mail/'):
                raise Problem('客户取件入口已关闭，请使用客户端一键登录',410)
            if path=='/api/ops/accounts/launch/start':
                with connect() as c:
                    user=self.guard(c);self.limit(c,'account-launch:'+user['id'],6,60)
                    result=account_login.start(c,user,text_value(data,'id',40,True),DB.parent,self)
                self.send_json(result);return
            if path.startswith('/api/client/account-login/'):
                if self.headers.get('Origin') is not None:raise Problem('此接口仅供客户端使用',403)
                action=path.removeprefix('/api/client/account-login/')
                bearer=self.headers.get('Authorization','')
                token=bearer[7:] if bearer.startswith('Bearer ') else ''
                if action=='mail':result=account_login.mail(connect,token,DB.parent)
                else:
                    with connect() as c:
                        self.limit(c,'account-native:'+self.client_address[0],120,60)
                        if action=='claim':result=account_login.claim(c,data.get('ticket'),DB.parent)
                        elif action=='status':result=account_login.status(c,token,DB.parent)
                        elif action=='report':result=account_login.report(c,token,data,DB.parent)
                        else:raise Problem('接口不存在',404)
                self.send_json(result);return
            if path=='/api/admin/mail/check':
                with connect() as c:
                    user=dict(self.guard(c,True));self.limit(c,'mail-check:'+user['id'],2,60)
                result=mail_diagnostics.check()
                with connect() as c:
                    user=self.guard(c,True);audit(c,user,'mail_connection_checked','mail')
                self.send_json({'mail_check':result});return
            if path=='/api/admin/registration/code':
                with connect() as c:
                    user=dict(self.guard(c,True));self.limit(c,'registration-code:'+user['id'],10,60)
                if not check_password(text_value(data,'password',128,True),user['password']):raise Problem('当前澄路管理密码不正确',403)
                result=pickup.retrieve(connect,user,text_value(data,'id',40,True))
                self.send_json(result);return
            if path in ('/api/payments/create','/api/payments/check'):
                with connect() as c:user=dict(self.guard(c))
                result=payments.start(connect,user,data,self) if path.endswith('/create') else payments.check(connect,user,text_value(data,'id',50,True),self)
                self.send_json({'payment':result});return
            if path in ('/api/login','/api/register'):
                with connect() as c:self.limit(c,'auth:'+self.client_address[0],40)
            with connect() as c:
                c.execute('BEGIN IMMEDIATE')
                result=self.post_api(c,path,data)
                if isinstance(result,tuple):result,cookie=result
            self.send_json(result,cookie=cookie)
        except (Problem, operations.OpsError) as e:self.send_json({'error':e.message},e.code)
        except integration_config.ConfigError as e:self.send_json({'error':str(e)},503)
        except sqlite3.IntegrityError:self.send_json({'error':'记录冲突，请检查输入后重试'},409)
        except Exception:self.send_json({'error':'服务器暂时无法处理请求'},500)
    def get_api(self,c,path):
        if path=='/api/client/device/ai-accounts':
            if self.headers.get('Origin') is not None:raise Problem('设备接口不接受浏览器来源请求',403)
            return {'data':client_login.listing(c,self.headers.get('Authorization','').removeprefix('Bearer '),DB.parent)}
        if path=='/api/client/device/config':
            if self.headers.get('Origin') is not None:raise Problem('设备接口不接受浏览器来源请求',403)
            return {'data':client_authority.device_api(c,self.headers.get('Authorization','').removeprefix('Bearer '),'config',{},DB.parent)}
        if path=='/api/storefront':return storefront_admin.public(c)
        if path=='/api/auth/options':return email_auth.public_options()
        if path=='/api/me':
            user=self.session(c,False)
            return {'user':user_public(user) if user else None,'csrf':user['csrf'] if user else None}
        if path=='/api/products':return {'products':[dict(r) for r in c.execute('SELECT * FROM products WHERE active=1')],'settings':{r['key']:r['value'] for r in c.execute("SELECT * FROM settings WHERE key IN ('contactUrl','contactLabel','macDownloadUrl','windowsDownloadUrl','clientVersion')")}}
        user=self.guard(c,path.startswith('/api/admin/'))
        if path=='/api/admin/claude-coverage/policy':return claude_coverage.policy(c)
        if path=='/api/admin/claude-coverage':return claude_coverage.admin_status(c)
        if path=='/api/sync':return storefront_admin.sync_revision(c,user)
        if path=='/api/admin/customer-assignments':return customer_assignments.listing(c)
        if path=='/api/admin/dashboard':return operations_dashboard.summary(c)
        if path=='/api/admin/account-login-attempts':return account_login.listing(c)
        if path=='/api/admin/supply':return supply_automation.listing(c)
        if path=='/api/admin/storefront':return storefront_admin.admin(c)
        if path in ('/api/network/ingress','/api/admin/network/ingress'):return ingress_authority.listing(c,user)
        if path=='/api/admin/upstream-tasks':return service_lifecycle.tasks(c)
        if path in ('/api/client/licenses','/api/admin/client/licenses'):return client_authority.listing(c,user)
        if path=='/api/payments':
            config=integration_config.load();ready=integration_config.readiness(config);manual=config.get('manual_payment',{})
            return {'payments':[payments.public(r) for r in c.execute('SELECT * FROM payment_intents WHERE user_id=? ORDER BY created_at DESC',(user['id'],))], 'channels':[name for name in ('wechat','alipay') if ready[name]['configured'] and ready[name]['enabled']], 'manual_channels':[name for name in ('wechat','alipay') if manual.get(name+'_qr_file')], 'payee_name':manual.get('payee_name','')}
        if path=='/api/admin/mailbox-jobs':
            worker=getattr(self.server,'mailbox_worker',None)
            return dict(mailbox_jobs.listing(c),worker_running=bool(worker and worker.thread and worker.thread.is_alive()))
        if path=='/api/admin/payments':return {'payments':[dict(payments.public(r),email=r['email'],provider_reference=r['provider_reference']) for r in c.execute('SELECT p.*,u.email FROM payment_intents p JOIN users u ON u.id=p.user_id ORDER BY p.created_at DESC')]}
        if path=='/api/admin/integrations':
            config=integration_config.load();manual=config.get('manual_payment',{})
            return {'free_ip_screening':free_ip_screening.status(),'integrations':integration_config.readiness(config),'mail_check':mail_diagnostics.latest(config),'manual_channels':[name for name in ('wechat','alipay') if manual.get(name+'_qr_file')],'payee_name':manual.get('payee_name','')}
        result=operations.get(c,user,path)
        if result is not None:return result
        if path=='/api/orders':return {'orders':[order_dict(c,r) for r in c.execute('SELECT * FROM orders WHERE user_id=? ORDER BY created_at DESC,id DESC',(user['id'],))]}
        if path=='/api/tickets':return {'tickets':self.tickets(c,user)}
        if path=='/api/admin/overview':
            return {'orders':[dict(order_dict(c,r),email=r['email']) for r in c.execute('SELECT o.*,u.email FROM orders o JOIN users u ON o.user_id=u.id ORDER BY o.created_at DESC,o.id DESC')], 'products':[dict(r) for r in c.execute('SELECT * FROM products')], 'tickets':self.tickets(c,user), 'customers':[dict(r) for r in c.execute("SELECT u.id,u.email,u.created_at,COUNT(o.id) AS order_count FROM users u LEFT JOIN orders o ON u.id=o.user_id WHERE u.role='customer' GROUP BY u.id ORDER BY u.created_at DESC")], 'settings':{r['key']:r['value'] for r in c.execute('SELECT * FROM settings')},'audit':[dict(r) for r in c.execute('SELECT a.action,a.target,a.created_at,u.email FROM audit a LEFT JOIN users u ON a.actor_id=u.id ORDER BY a.id DESC LIMIT 100')]}
        raise Problem('接口不存在',404)
    def tickets(self,c,user):
        rows=c.execute('SELECT t.*,u.email FROM tickets t JOIN users u ON t.user_id=u.id '+('' if user['role']=='admin' else 'WHERE t.user_id=? ')+'ORDER BY t.updated_at DESC',() if user['role']=='admin' else (user['id'],)).fetchall()
        result=[]
        for r in rows:
            t=dict(r);t['messages']=[dict(m) for m in c.execute('SELECT m.body,m.created_at,u.role FROM messages m JOIN users u ON u.id=m.user_id WHERE ticket_id=? ORDER BY m.id',(r['id'],))];result.append(t)
        return result
    def post_api(self,c,path,data):
        if path in ('/api/register','/api/login'):
            email=text_value(data,'email',254,True).lower();password=text_value(data,'password',128,True)
            if not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',email):raise Problem('请输入有效邮箱')
            if path=='/api/register':
                if len(password)<10:raise Problem('密码至少 10 位')
                if c.execute('SELECT id FROM users WHERE email=?',(email,)).fetchone():raise Problem('此邮箱已注册，请登录',409)
                user_id=uid('u_');c.execute('INSERT INTO users VALUES(?,?,?,?,?)',(user_id,email,password_hash(password),'customer',now()))
            user=c.execute('SELECT * FROM users WHERE email=?',(email,)).fetchone()
            if not user or not check_password(password,user['password']):raise Problem('邮箱或密码不正确',401)
            audit(c,user,'register' if path.endswith('register') else 'login',user['id'])
            return self.new_session(c,user)
        user=self.guard(c,path.startswith('/api/admin/'))
        if path=='/api/admin/customer-assignments':return customer_assignments.assign(c,user,data,DB.parent,self)
        if path=='/api/admin/claude-coverage/policy':return claude_coverage.configure(c,user,data,self)
        if path=='/api/admin/storefront/catalog':return storefront_admin.update_group(c,user,data,self)
        if path=='/api/admin/storefront/content':return storefront_admin.update_content(c,user,data,self)
        if path=='/api/admin/network/ingress/provision':return ingress_authority.provision(c,user,data,DB.parent,self)
        if path=='/api/admin/network/ingress/cancel':return ingress_authority.cancel(c,user,data,DB.parent,self)
        if path=='/api/admin/upstream-tasks/update':return service_lifecycle.update_task(c,user,data,self,DB.parent)
        if path=='/api/admin/ops/account/replace':
            import account_replacement
            return account_replacement.replace(c,user,data,DB.parent,self)
        if path=='/api/admin/client/licenses':return client_authority.issue(c,user,data,DB.parent,self)
        if path=='/api/admin/client/licenses/update':return client_authority.admin_update(c,user,data,DB.parent,self)
        if path=='/api/checkout':
            try:return storefront_checkout.checkout(c,user,data,self)
            except storefront_checkout.CheckoutError as e:raise Problem(e.message,e.code)
        if path in ('/api/ops/accounts/credentials/status','/api/ops/accounts/credentials/hide'):return account_vault.status(c,user,data.get('view_token'),path.endswith('/hide'))
        if path=='/api/ops/accounts/login':return pickup.login(c,user,text_value(data,'id',40,True),self)
        if path=='/api/admin/mailbox-jobs/preview':return mailbox_jobs.preview(c,text_value(data,'batch_id',40,True))
        if path=='/api/admin/mailbox-jobs/start':
            worker=getattr(self.server,'mailbox_worker',None)
            if worker is not None and (not worker.thread or not worker.thread.is_alive()):raise Problem('后台执行器已停止，请先重启服务核对任务',503)
            return mailbox_jobs.enqueue(c,user,data,self)
        if path=='/api/admin/mailbox-jobs/cancel':return mailbox_jobs.cancel(c,user,text_value(data,'id',40,True),self)
        if path=='/api/admin/supply/enqueue':return supply_automation.enqueue(c,user,data,self)
        if path=='/api/admin/supply/claim':return supply_automation.claim(c,user,data,self)
        if path=='/api/admin/supply/schedule':return supply_automation.schedule(c,user,data,self)
        if path=='/api/admin/supply/resolve':return supply_automation.resolve(c,user,data,self)
        if path=='/api/admin/supply/cancel':return supply_automation.cancel(c,user,data,self)
        if path=='/api/admin/registration/export':return registration.export_jobs(c,user,data,self)
        if path=='/api/admin/registration/import':return registration.import_results(c,user,data,self)
        result=operations.post(c,user,path,data,self)
        if result is not None:return result
        if path=='/api/logout':
            c.execute('DELETE FROM sessions WHERE token_hash=?',(user['token_hash'],));return {'ok':True},'chenglu_session=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0'
        if path=='/api/password':
            old=text_value(data,'old_password',128,True);new=text_value(data,'new_password',128,True)
            if not check_password(old,user['password']):raise Problem('原密码不正确')
            if len(new)<10:raise Problem('新密码至少 10 位')
            c.execute('UPDATE users SET password=? WHERE id=?',(password_hash(new),user['id']));c.execute('DELETE FROM sessions WHERE user_id=?',(user['id'],));audit(c,user,'change_password',user['id'])
            return self.new_session(c,user)
        if path=='/api/orders':
            self.limit(c,'orders:'+user['id'],30,3600)
            key=text_value(data,'request_key',80,True)
            existing=c.execute('SELECT order_id FROM idempotency WHERE user_id=? AND request_key=?',(user['id'],key)).fetchone()
            if existing:
                old=c.execute('SELECT * FROM orders WHERE id=?',(existing['order_id'],)).fetchone()
                if [p['id'] for p in json.loads(old['products'])]!=data.get('products') or old['notes']!=data.get('notes','').strip() or (old['renewal_of'] or '')!=data.get('renewal_of','').strip():raise Problem('同一请求键的内容不同',409)
                return {'id':existing['order_id']}
            ids=data.get('products',[])
            if not isinstance(ids,list) or not 1<=len(ids)<=4 or any(not isinstance(i,str) for i in ids) or len(set(ids))!=len(ids):raise Problem('请选择 1 至 4 款不同产品')
            rows=[]
            for product_id in ids:
                p=c.execute('SELECT id,name FROM products WHERE id=? AND active=1',(product_id,)).fetchone()
                if not p:raise Problem('产品不可选，请刷新产品列表')
                rows.append(dict(p))
            notes=text_value(data,'notes');renewal=text_value(data,'renewal_of',50)
            if renewal:
                original=c.execute('SELECT * FROM orders WHERE id=? AND user_id=?',(renewal,user['id'])).fetchone()
                if not original or original['status'] not in ('delivered','completed'):raise Problem('仅已交付订单可发起续费')
                if any(part['state']!='active' for part in service_lifecycle.components(c,renewal)):raise Problem('原订单有停用或退款权益，请先联系售后核对续费方案',409)
                if not set(data['products']).issubset({p['id'] for p in json.loads(original['products'])}):raise Problem('续费产品必须来自原订单')
            order_id=uid('CL');t=now()
            c.execute('INSERT INTO orders(id,user_id,products,notes,status,renewal_of,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?)',(order_id,user['id'],encode(rows),notes,'pending_review',renewal or None,t,t))
            c.execute('INSERT INTO idempotency VALUES(?,?,?)',(user['id'],key,order_id));self.event(c,user,order_id,'created','客户提交需求'+('（续费）' if renewal else ''))
            return {'id':order_id}
        match=re.fullmatch('/api/(admin/)?orders/([A-Za-z0-9_]+)/action',path)
        if match:return self.order_action(c,user,match.group(2),data,bool(match.group(1)))
        if path=='/api/tickets':
            self.limit(c,'tickets:'+user['id'],20,3600)
            order_id=text_value(data,'order_id',50);subject=text_value(data,'subject',120,True);body=text_value(data,'body',4000,True)
            if order_id and not c.execute('SELECT id FROM orders WHERE id=? AND user_id=?',(order_id,user['id'])).fetchone():raise Problem('订单不存在',404)
            request_key=text_value(data,'request_key',80)
            fingerprint=hashlib.sha256(encode([order_id,subject,body]).encode()).hexdigest()
            if request_key:
                previous=c.execute('SELECT * FROM support_requests WHERE user_id=? AND request_key=?',(user['id'],request_key)).fetchone()
                if previous:
                    if previous['fingerprint']!=fingerprint:raise Problem('同一提交标识的内容已变化，请重新提交',409)
                    return {'id':previous['ticket_id']}
            ticket_id=uid('T');t=now();c.execute('INSERT INTO tickets VALUES(?,?,?,?,?,?,?)',(ticket_id,user['id'],order_id or None,subject,'open',t,t));c.execute('INSERT INTO messages(ticket_id,user_id,body,created_at) VALUES(?,?,?,?)',(ticket_id,user['id'],body,t));audit(c,user,'create_ticket',ticket_id)
            if request_key:c.execute('INSERT INTO support_requests VALUES(?,?,?,?)',(user['id'],request_key,fingerprint,ticket_id))
            return {'id':ticket_id}
        match=re.fullmatch('/api/tickets/([A-Za-z0-9_-]+)/(reply|close)',path)
        if match:
            ticket=c.execute('SELECT * FROM tickets WHERE id=?',(match.group(1),)).fetchone()
            if not ticket or (user['role']!='admin' and ticket['user_id']!=user['id']):raise Problem('工单不存在',404)
            status='closed'
            if match.group(2)=='reply':
                body=text_value(data,'body',4000,True);c.execute('INSERT INTO messages(ticket_id,user_id,body,created_at) VALUES(?,?,?,?)',(ticket['id'],user['id'],body,now()));status='replied' if user['role']=='admin' else 'open'
            c.execute('UPDATE tickets SET status=?,updated_at=? WHERE id=?',(status,now(),ticket['id']));audit(c,user,'ticket_'+match.group(2),ticket['id']);return {'ok':True}
        if path=='/api/admin/product':
            product_id=text_value(data,'id',30,True);name=text_value(data,'name',60,True);brand=text_value(data,'brand',80,True);description=text_value(data,'description',300,True);tag=text_value(data,'tag',30,True)
            if type(data.get('active')) is not bool:raise Problem('商品状态不正确')
            if not c.execute('SELECT 1 FROM products WHERE id=?',(product_id,)).fetchone():raise Problem('商品不存在',404)
            c.execute('UPDATE products SET name=?,brand=?,description=?,tag=?,active=? WHERE id=?',(name,brand,description,tag,int(data['active']),product_id));audit(c,user,'update_product',product_id);return {'ok':True}
        if path=='/api/admin/settings':
            for key in ('contactUrl','contactLabel','macDownloadUrl','windowsDownloadUrl','clientVersion','paymentInstructions'):
                if key not in data:continue
                value=text_value(data,key,2000)
                if key.endswith('Url') and value and (urlparse(value).scheme!='https' or not urlparse(value).netloc or urlparse(value).username or urlparse(value).password):raise Problem('公开链接必须为有效 HTTPS 地址')
                c.execute('UPDATE settings SET value=? WHERE key=?',(value,key))
            audit(c,user,'update_settings','site');return {'ok':True}
        raise Problem('接口不存在',404)
    def event_audit(self,c,user,action,target):
        audit(c,user,action,target)
    def event(self,c,user,order_id,action,note):
        c.execute('INSERT INTO order_events(order_id,actor_id,action,note,created_at) VALUES(?,?,?,?,?)',(order_id,user['id'],action,note,now()));audit(c,user,action,order_id)
    def order_action(self,c,user,order_id,data,admin):
        row=c.execute('SELECT * FROM orders WHERE id=?',(order_id,)).fetchone()
        if not row or (not admin and row['user_id']!=user['id']):raise Problem('订单不存在',404)
        if type(data.get('version')) is not int or data['version']!=row['version']:raise Problem('订单已更新，请刷新后再操作',409)
        action=text_value(data,'action',40,True);state=row['status'];changes={};note=''
        def require(*states):
            if state not in states:raise Problem('当前订单状态不能执行此操作',409)
        if action in ('claude_refund_options','preview_claude_refund','claude_refund'):
            if admin:raise Problem('封号退款须由订单客户发起',403)
            if action=='claude_refund_options':return claude_refunds.options(c,row,data,DB.parent)
            if action=='preview_claude_refund':return {'quote':claude_refunds.quote(c,row,data,DB.parent)}
            ident,quote=claude_refunds.create(c,row,data,DB.parent)
            if quote['basis']=='membership':
                refund_id=service_lifecycle.open_refund(c,row,user,dict(data,kind='membership'),DB.parent)
                c.execute('UPDATE claude_refund_claims SET component_refund_id=? WHERE id=?',(refund_id,ident))
                c.execute('UPDATE orders SET version=version+1,updated_at=? WHERE id=?',(now(),order_id))
                self.event(c,user,order_id,'claude_refund','封号退款已提交，等待人工核验保障条件；金额按事发时剩余期限锁定')
                return {'order':order_dict(c,c.execute('SELECT * FROM orders WHERE id=?',(order_id,)).fetchone())}
            action='request_refund'
        if action=='network_terms':
            if not admin:raise Problem('需要管理员权限',403)
            ingress_authority.set_terms(c,row,data)
            c.execute('UPDATE orders SET version=version+1,updated_at=? WHERE id=?',(now(),order_id))
            self.event(c,user,order_id,'network_terms','更新自营网络条款；付款前需重新确认')
            return {'order':order_dict(c,c.execute('SELECT * FROM orders WHERE id=?',(order_id,)).fetchone())}
        if action in ('allocate_components','component_refund','complete_component_refund','reject_component_refund'):
            if action=='component_refund':
                if admin:raise Problem('分项退款须由订单客户发起',403)
                service_lifecycle.open_refund(c,row,user,data,DB.parent)
            else:
                if not admin:raise Problem('需要管理员权限',403)
                if action=='allocate_components':service_lifecycle.allocate(c,row,data)
                elif action=='complete_component_refund':
                    claim=claude_refunds.pending(c,order_id,data.get('refund_id'))
                    service_lifecycle.finish_refund(c,row,data)
                    claude_refunds.reviewed(c,claim,user,'completed',data.get('review_note',''))
                else:
                    claim=claude_refunds.pending(c,order_id,data.get('refund_id'))
                    service_lifecycle.reject_refund(c,row,data)
                    claude_refunds.reviewed(c,claim,user,'rejected',data.get('note',''))
            c.execute('UPDATE orders SET version=version+1,updated_at=? WHERE id=?',(now(),order_id))
            self.event(c,user,order_id,action,'分项权益记录已更新')
            return {'order':order_dict(c,c.execute('SELECT * FROM orders WHERE id=?',(order_id,)).fetchone())}
        if action in ('accept_quote','wallet_pay','payment_report','mark_paid'):service_lifecycle.payment_check(c,row)
        if admin:
            if action=='quote':
                require('pending_review','quoted','awaiting_payment');amount=data.get('amount_cents')
                if type(amount) is not int or not 0<amount<=100000000:raise Problem('请输入有效金额（分）')
                days=data.get('valid_days',7)
                if type(days) is not int or not 1<=days<=30:raise Problem('方案有效期为 1 至 30 天')
                changes.update(status='quoted',amount_cents=amount,plan=text_value(data,'plan',4000,True),payment_info=text_value(data,'payment_info',2000,True),quote_expires=now()+days*86400);note='方案已确认，请客户查看权益、金额和付款说明'
            elif action=='reject_payment':require('payment_review');changes['status']='awaiting_payment';note=text_value(data,'note',1000,True)
            elif action=='mark_paid':
                require('payment_review');reference=text_value(data,'note',1000,True)
                operations.receipt(c,reference,'order',order_id)
                changes['status']='paid';note='收款已核实：'+reference
            elif action=='start_delivery':require('paid');changes['status']='delivering';note='已开始准备交付'
            elif action=='deliver':
                require('paid','delivering');operations.delivery_check(c,row,DB.parent)
                changes.update(status='delivered',delivery=text_value(data,'delivery',6000,True));note='交付内容已更新，请客户查看并验收'
            elif action=='cancel':require('pending_review','quoted','awaiting_payment');changes['status']='cancelled';note=text_value(data,'note',1000,True)
            elif action=='refund':
                require('refund_requested')
                remaining=service_lifecycle.full_refund_check(c,row)
                claim=claude_refunds.pending(c,order_id)
                quoted=claude_refunds.approved_amount(claim,data)
                if quoted is not None:
                    if quoted>remaining:raise Problem('已退金额发生变化，请人工核对，不能超退',409)
                    remaining=quoted
                operations.refund_check(c,order_id)
                if c.execute("SELECT 1 FROM account_inventory WHERE order_id=? AND status!='revoked'",(order_id,)).fetchone():raise Problem('请先实际回收已交付账号权限，并在账号供给中记录回收结果',409)
                if c.execute("SELECT 1 FROM wallet_ledger WHERE kind='purchase' AND reference=?",(order_id,)).fetchone():
                    if remaining:operations.ledger(c,row['user_id'],remaining,'order_refund',order_id)
                    changes.update(status='refunded',refund_reference='已原路退回站内余额');note='订单退款已退回客户余额'
                else:
                    reference=text_value(data,'refund_reference',1000,True)
                    if remaining:operations.receipt(c,reference,'order_refund',order_id)
                    changes.update(status='refunded',refund_reference=reference);note='退款已实际完成，退款凭据已记录'
                claude_refunds.reviewed(c,claim,user,'completed',data.get('review_note',''))
            elif action=='reject_refund':
                require('refund_requested')
                service_lifecycle.cancel_unstarted(c,order_id+':full-refund:',data)
                if c.execute("SELECT 1 FROM account_renewals WHERE order_id=? AND status='reversed'",(order_id,)).fetchone():raise Problem('续费权益已回收，请完成退款，不能直接驳回恢复订单',409)
                changes['status']=row['refund_from'];note='退款申请未通过：'+text_value(data,'note',1000,True)
                claude_refunds.reviewed(c,claude_refunds.pending(c,order_id),user,'rejected',data['note'])
            else:raise Problem('不支持的管理操作')
        else:
            if action=='wallet_pay':
                require('awaiting_payment')
                if row['quote_expires']<now():raise Problem('方案已过期，请申请更新')
                operations.ledger(c,user['id'],-row['amount_cents'],'purchase',order_id)
                changes['status']='paid';note='客户使用余额付款，账本已扣减'
            elif action=='accept_quote':
                require('quoted')
                if row['quote_expires']<now():raise Problem('方案已过期，请通过工单申请更新')
                changes['status']='awaiting_payment';note='客户已确认方案'
            elif action=='payment_report':
                require('awaiting_payment')
                if row['quote_expires']<now():raise Problem('付款期限已过，请通过工单申请处理；如已付款，请提供支付参考号')
                changes.update(status='payment_review',payment_reference=text_value(data,'payment_reference',1000,True));note='客户已提交付款参考号，等待核实'
            elif action=='confirm_receipt':
                require('delivered');operations.delivery_check(c,row,DB.parent)
                changes['status']='completed';note='客户已确认交付完成'
            elif action=='cancel':require('pending_review','quoted','awaiting_payment');changes['status']='cancelled';note='客户取消需求'
            elif action=='request_refund':
                require('paid','delivering','delivered','completed')
                if c.execute("SELECT 1 FROM component_refunds WHERE order_id=? AND state='requested'",(order_id,)).fetchone():raise Problem('请先处理进行中的分项退款',409)
                if service_lifecycle.components(c,order_id) and not row['renewal_of'] and c.execute("SELECT 1 FROM orders WHERE renewal_of=? AND status IN ('paid','delivering','delivered','completed','refund_requested')",(order_id,)).fetchone():raise Problem('请先处理关联续费订单，再退原套餐',409)
                service_lifecycle.ensure_refund_tasks(c,row,'all',DB.parent,'整单退款',order_id+':full-refund:'+str(row['version']))
                changes.update(status='refund_requested',refund_from=state,refund_reason=text_value(data,'reason',2000,True));note='客户发起退款申请'
            else:raise Problem('不支持的客户操作')
        if action=='quote':
            c.execute('DELETE FROM order_components WHERE order_id=?',(order_id,))
            c.execute('INSERT INTO quote_history(order_id,version,amount_cents,plan,payment_info,created_at) VALUES(?,?,?,?,?,?)',(order_id,row['version']+1,changes['amount_cents'],changes['plan'],changes['payment_info'],now()))
        changes.update(updated_at=now(),version=row['version']+1)
        c.execute('UPDATE orders SET '+','.join(k+'=?' for k in changes)+' WHERE id=?',(*changes.values(),order_id));self.event(c,user,order_id,action,note)
        return {'order':order_dict(c,c.execute('SELECT * FROM orders WHERE id=?',(order_id,)).fetchone())}

class ApplicationServer(ThreadingHTTPServer):
    daemon_threads=False
    def __init__(self,*args,**kwargs):
        self.request_slots=threading.BoundedSemaphore(32)
        super().__init__(*args,**kwargs)
    def process_request(self,request,address):
        if not self.request_slots.acquire(blocking=False):
            try:
                request.settimeout(1)
                request.sendall(b'HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\nRetry-After: 2\r\n\r\n')
            except OSError:pass
            finally:self.shutdown_request(request)
            return
        try:super().process_request(request,address)
        except Exception:self.request_slots.release();raise
    def process_request_thread(self,request,address):
        try:super().process_request_thread(request,address)
        finally:self.request_slots.release()

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--port',type=int,default=4178);parser.add_argument('--host',default='127.0.0.1');parser.add_argument('--init-only',action='store_true');parser.add_argument('--reset-password',metavar='EMAIL');parser.add_argument('--backup',action='store_true');args=parser.parse_args()
    if args.backup:
        from scripts.database_admin import backup_database, RecoveryError
        backup=DATA/('backup-'+datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f')+'.sqlite3')
        try:backup_database(DB,backup)
        except (RecoveryError,OSError,sqlite3.Error) as error:raise SystemExit('备份未完成：'+str(error))
        print('备份及校验清单已生成：'+str(backup));return
    try:runtime_config.validate()
    except runtime_config.RuntimeConfigError as error:raise SystemExit(str(error))
    initialize();bootstrap_admin()
    if args.reset_password:
        import getpass
        password=getpass.getpass('新密码（至少 10 位，不回显）：')
        if len(password)<10:raise SystemExit('密码太短')
        if password!=getpass.getpass('再次输入新密码：'):raise SystemExit('密码不一致')
        with connect() as c:
            u=c.execute('SELECT * FROM users WHERE email=?',(args.reset_password.lower(),)).fetchone()
            if not u:raise SystemExit('账号不存在')
            c.execute('UPDATE users SET password=? WHERE id=?',(password_hash(password),u['id']))
            c.execute('DELETE FROM sessions WHERE user_id=?',(u['id'],));audit(c,u,'operator_password_reset',u['id'])
        print('密码已重置，所有旧会话已失效。');return
    if args.init_only:print('数据库初始化完成。首次管理员凭据保存在 .data/首次管理员登录.txt（请勿发布）。');return
    server=ApplicationServer((args.host,args.port),Handler);server.allowed_hosts={f'127.0.0.1:{args.port}',f'localhost:{args.port}'}
    server.allowed_hosts.update(x.strip() for x in os.environ.get('CHENGLU_ALLOWED_HOSTS','').split(',') if x.strip())
    print(f'澄路前台：http://127.0.0.1:{args.port}/\n澄路后台：http://127.0.0.1:{args.port}/admin.html',flush=True)
    worker=mailbox_jobs.Worker(connect,DATA);server.mailbox_worker=worker
    if not worker.start():raise SystemExit("邮箱执行器已由另一服务持有；请勿对同一数据目录启动多个实例")
    screening_stop=free_ip_screening.start_worker() if os.environ.get('CHENGLU_IP_PROVIDER','free')=='free' else threading.Event()
    def stop_signal(signum,frame):
        raise KeyboardInterrupt()
    signal.signal(signal.SIGTERM,stop_signal)
    try:server.serve_forever()
    except KeyboardInterrupt:pass
    finally:screening_stop.set();worker.stop();server.server_close()
if __name__=='__main__':main()
