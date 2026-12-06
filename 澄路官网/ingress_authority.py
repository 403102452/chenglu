"""Website-owned ingress jobs. HTTP handlers only enqueue; a private worker performs IPC.

No unauthenticated control endpoint, shell commands, provider passwords in responses, or
assumption that a signed website configuration proves a clean public exit.
"""
import network_notices
import network_diagnostics
import hashlib,http.client,ipaddress,json,os,re,secrets,socket,stat,time,uuid
import threading
from concurrent.futures import ThreadPoolExecutor,wait,FIRST_COMPLETED
from contextlib import contextmanager
from pathlib import Path
from operations import OpsError

LEASE_MS=90000
FRESH_MS=15000

def stamp():return int(time.time()*1000)
def packed(v):return json.dumps(v,sort_keys=True,separators=(',',':'))
def digest(v):return hashlib.sha256(packed(v).encode()).hexdigest()
def fail(message,code=409):raise OpsError(message,code)

def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS ingress_terms(order_id TEXT PRIMARY KEY REFERENCES orders(id),policy TEXT NOT NULL,created INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS ingress_jobs(
      id TEXT PRIMARY KEY,request_key TEXT UNIQUE NOT NULL,request_hash TEXT NOT NULL,
      license_id TEXT NOT NULL REFERENCES client_licenses(id),username TEXT UNIQUE NOT NULL,binding TEXT UNIQUE NOT NULL,
      secret TEXT NOT NULL,config_hash TEXT NOT NULL,policy TEXT NOT NULL,name TEXT NOT NULL,
      exit_id TEXT NOT NULL,allocated INTEGER NOT NULL DEFAULT 0,cancelled INTEGER NOT NULL DEFAULT 0,
      state TEXT NOT NULL DEFAULT 'pending',receipt TEXT,checked INTEGER,remote_revision INTEGER,remote_epoch INTEGER,
      created INTEGER NOT NULL,updated INTEGER NOT NULL);
    CREATE UNIQUE INDEX IF NOT EXISTS ingress_job_live ON ingress_jobs(license_id) WHERE state NOT IN ('stopped','review-required');
    ''')
    if 'transport' not in {r[1] for r in c.execute('PRAGMA table_info(ingress_jobs)')}:
        c.execute("ALTER TABLE ingress_jobs ADD COLUMN transport TEXT NOT NULL DEFAULT 'local-owner-unix-socket'")

    network_notices.initialize(c)

def policy(value):
    fields={'monthlyBytes','rateMbps','connections','overage','existingConnections','graceSeconds','video','downloads'}
    if not isinstance(value,dict) or set(value)!=fields:fail('请完整填写网络条款，不得省略超限或存量连接策略',400)
    out=dict(value)
    for key,maximum in [('monthlyBytes',2**53-1),('rateMbps',1000000),('connections',1000000)]:
        v=out[key]
        if v is not None and (type(v) is not int or not 1<=v<=maximum):fail('网络额度必须为正整数或 null（明确不限）',400)
    if out['overage'] not in ('suspend','notify') or out['existingConnections'] not in ('disconnect','grace'):fail('请明确超限与存量连接策略',400)
    if any(out[k] not in ('unspecified','allowed','excluded') for k in ('video','downloads')):fail('流量用途条款无效',400)
    grace=out['graceSeconds']
    if out['existingConnections']=='grace':
        if type(grace) is not int or not 1<=grace<=86400:fail('宽限必须明确为 1–86400 秒',400)
    elif grace is not None:fail('立即断开不能配置宽限',400)
    return out

def execution_policy(value):return {k:v for k,v in policy(value).items() if k not in ('video','downloads')}

def set_terms(c,order,data):
    if order['status'] not in ('pending_review','quoted','awaiting_payment'):fail('网络条款只能在付款前确定')
    import service_lifecycle
    kinds,_=service_lifecycle.expected(order)
    if 'network' not in kinds:fail('此订单没有自营网络权益')
    p=policy(data.get('policy'))
    if data.get('confirmed') is not True:fail('请确认不限额度和流量用途条款',400)
    c.execute('INSERT INTO ingress_terms VALUES(?,?,?) ON CONFLICT(order_id) DO UPDATE SET policy=excluded.policy,created=excluded.created',(order['id'],packed(p),stamp()))
    # Changing terms after accept_quote requires fresh acceptance; never silently
    # alter the contract the customer already agreed to.
    c.execute("UPDATE orders SET status=CASE WHEN status='awaiting_payment' THEN 'quoted' ELSE status END WHERE id=?",(order['id'],))

def get_terms(c,order_id):
    row=c.execute('SELECT policy FROM ingress_terms WHERE order_id=?',(order_id,)).fetchone()
    return json.loads(row['policy']) if row else None

def configuration(env=None):
    env=os.environ if env is None else env
    name=env.get('CHENGLU_INGRESS_CONFIG')
    if not name:fail('尚未配置私有入口执行器',503)
    try:
        path=Path(name);info=path.lstat()
        if not path.is_absolute() or not stat.S_ISREG(info.st_mode) or info.st_uid!=os.geteuid() or info.st_mode&0o077 or info.st_size>8192:raise ValueError()
        with path.open('rb') as f:
            opened=os.fstat(f.fileno())
            if (opened.st_dev,opened.st_ino)!=(info.st_dev,info.st_ino):raise ValueError()
            v=json.loads(f.read(8193))
        base={'server','port','tls','expectedIPv4'}
        if not isinstance(v,dict) or (set(v)-{'sni','entries'}) not in (base|{'directory'},base|{'control'}):raise ValueError()
        if 'control' in v:
            import ingress_transport
            v['control']=ingress_transport.validate(v['control'])
        else:
            d=Path(v['directory'])
            if not d.is_absolute():raise ValueError()
            i=d.lstat()
            if not stat.S_ISDIR(i.st_mode) or i.st_uid!=os.geteuid() or i.st_mode&0o077:raise ValueError()
        if not isinstance(v['server'],str) or not re.fullmatch(r'[A-Za-z0-9.-]{1,253}',v['server']):raise ValueError()
        if type(v['port']) is not int or not 1<=v['port']<=65535 or type(v['tls']) is not bool:raise ValueError()
        if not v['tls'] and (v['server']!='127.0.0.1' or env.get('CHENGLU_PRODUCTION')=='1'):raise ValueError()
        def host(value):
            return isinstance(value,str) and len(value)<=253 and all(re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?',p) for p in value.split('.'))
        if 'sni' in v and (not v['tls'] or not host(v['sni'])):raise ValueError()
        if 'entries' in v:
            entries=v['entries']
            if not isinstance(entries,list) or not 1<=len(entries)<=4 or not v['tls'] or not host(v.get('sni')) or not host(v['server']):raise ValueError()
            try:ipaddress.ip_address(v['sni'])
            except ValueError:pass
            else:raise ValueError()
            seen={(v['server'].lower(),v['port'])}
            for entry in entries:
                if not isinstance(entry,dict) or set(entry)!={'server','port'} or not host(entry['server']) or type(entry['port']) is not int or not 1<=entry['port']<=65535:raise ValueError()
                key=(entry['server'].lower(),entry['port'])
                if key in seen:raise ValueError()
                seen.add(key)
        if not isinstance(v['expectedIPv4'],str):raise ValueError()
        ip=ipaddress.ip_address(v['expectedIPv4'])
        if ip.version!=4 or not ip.is_global:raise ValueError()
        return v
    except (OSError,ValueError,TypeError,KeyError):fail('入口配置需为私有文件、私有 socket 或固定证书的双向 TLS 参数',503)

class ControlError(Exception):
    def __init__(self,status=None):self.status=status

class UnixHTTP(http.client.HTTPConnection):
    def __init__(self,path):super().__init__('localhost',timeout=5);self.path=path
    def connect(self):
        self.sock=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout);self.sock.connect(self.path)

def control(config,body):
    if 'control' in config:
        import ingress_transport
        try:return ingress_transport.call(config['control'],body)
        except Exception as error:raise ControlError(getattr(error,'status',None)) from None
    path=Path(config['directory'])/'control.sock' 
    try:
        directory=path.parent.lstat();info=path.lstat()
        if not stat.S_ISDIR(directory.st_mode) or directory.st_uid!=os.geteuid() or directory.st_mode&0o077:raise ValueError()
        if not stat.S_ISSOCK(info.st_mode) or info.st_uid!=os.geteuid() or info.st_mode&0o077:raise ValueError()
        data=packed(body).encode()
        if len(data)>8192:raise ValueError()
        conn=UnixHTTP(str(path))
        try:
            conn.request('POST','/control',data,{'Host':'localhost','Content-Type':'application/json','Connection':'close'})
            response=conn.getresponse();raw=response.read(65537)
            if response.status!=200:raise ControlError(response.status)
            if len(raw)>65536:raise ValueError()
            value=json.loads(raw)
            return value['data']
        finally:conn.close()
    except ControlError:raise
    except (OSError,ValueError,TypeError,KeyError,http.client.HTTPException):raise ControlError()

def authorized(c,license):
    import client_authority,service_lifecycle
    try:
        client_authority._live(c,license)
        u=c.execute('SELECT role FROM users WHERE id=?',(license['user_id'],)).fetchone()
        if not u or u['role']!='customer' or c.execute('SELECT 1 FROM client_customer_status WHERE user_id=? AND banned!=0',(license['user_id'],)).fetchone():return False
        return service_lifecycle.network_end(c,license['order_id']) not in (None,0)
    except OpsError:return False

def provision(c,user,data,directory,h):
    import client_authority,service_lifecycle
    if user['role']!='admin':fail('需要管理员权限',403)
    cfg=configuration();key=data.get('requestKey');name=data.get('name')
    if not isinstance(key,str) or not re.fullmatch(r'[A-Za-z0-9_-]{8,128}',key):fail('开通请求编号无效',400)
    if not isinstance(name,str) or not name.strip() or len(name)>100:fail('出口名称无效',400)
    if data.get('confirmed') is not True:fail('请确认使用订单网络条款开通',400)
    request=digest({'licenseId':data.get('licenseId'),'name':name,'config':cfg})
    existing=c.execute('SELECT * FROM ingress_jobs WHERE request_key=?',(key,)).fetchone()
    if existing:
        if existing['request_hash']!=request:fail('请求编号已用于其他开通内容')
        return {'job':safe(existing)}
    l=c.execute('SELECT * FROM client_licenses WHERE id=?',(data.get('licenseId'),)).fetchone()
    if not l or not authorized(c,l):fail('客户、授权或网络权益不可用')
    terms=get_terms(c,l['order_id'])
    if terms is None:fail('订单未在付款前确认网络条款，不能开通执行器')
    # Content classification is not implemented. Never pretend exclusions are enforced.
    if any(terms[k]=='excluded' for k in ('video','downloads')):fail('当前执行器不能可靠识别视频/下载，不能承诺执行排除条款')
    values=client_authority._open(directory,l['id'],l['secret'])
    if values['exits'] or service_lifecycle.pending_network(c,l['id']):fail('请先完成旧出口回收；执行器不会覆盖已有配置')
    if c.execute("SELECT 1 FROM ingress_jobs WHERE license_id=? AND state NOT IN ('stopped','review-required')",(l['id'],)).fetchone():fail('此授权已有开通或撤权任务')
    ident=str(uuid.uuid4());username='cl_'+uuid.uuid4().hex;binding='cl_'+digest([ident,l['id'],username,digest(cfg)])
    secret=client_authority._seal(directory,ident,{'password':secrets.token_urlsafe(32)})
    now=stamp()
    c.execute('INSERT INTO ingress_jobs(id,request_key,request_hash,license_id,username,binding,secret,config_hash,policy,name,exit_id,created,updated,transport) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
              (ident,key,request,l['id'],username,binding,secret,digest(cfg),packed(terms),name,str(uuid.uuid4()),now,now,'pinned-mutual-tls' if 'control' in cfg else 'local-owner-unix-socket'))
    h.event_audit(c,user,'ingress_provision',ident)
    return {'job':safe(c.execute('SELECT * FROM ingress_jobs WHERE id=?',(ident,)).fetchone())}

def safe(row):
    fresh=row['receipt'] is not None and row['checked'] is not None and 0<=stamp()-row['checked']<FRESH_MS
    v=json.loads(row['receipt']) if fresh else None
    return {'id':row['id'],'licenseId':row['license_id'],'name':row['name'],'state':row['state'] if fresh or row['state'] in ('pending','revoke-pending','review-required') else 'unknown',
            'desiredActive':not row['cancelled'],'policy':json.loads(row['policy']),'checkedAt':row['checked'] if fresh else None,
            'authority':row['transport'],'usage':v['usage'] if v else None,'connections':v['connections'] if v else None,
            'enabled':v['enabled'] if v else None,'leaseExpiresAt':v['expires'] if v else None,
            'measurementScope':'TCP admitted payload bytes; UTC month; no UDP','publicExitVerified':False,
            'diagnostics':network_diagnostics.project(v.get('diagnostics') if v else None,stamp())}

def listing(c,user,order_id=None):
    sql='SELECT j.* FROM ingress_jobs j JOIN client_licenses l ON l.id=j.license_id WHERE 1=1';args=[]
    if user['role']!='admin':sql+=' AND l.user_id=?';args.append(user['id'])
    if order_id:sql+=' AND l.order_id=?';args.append(order_id)
    return {'jobs':[safe(r)|{'quotaNotices':network_notices.history(c,r['id'])} for r in c.execute(sql+' ORDER BY j.created DESC',args)]}

def cancel(c,user,data,directory,h):
    import client_authority,service_lifecycle
    if user['role']!='admin':fail('需要管理员权限',403)
    if data.get('confirmed') is not True:fail('请确认停用自营接入',400)
    r=c.execute('SELECT * FROM ingress_jobs WHERE id=?',(data.get('id'),)).fetchone()
    if not r:fail('接入任务不存在',404)
    if not r['cancelled']:
        l=c.execute('SELECT * FROM client_licenses WHERE id=?',(r['license_id'],)).fetchone()
        values=client_authority._open(directory,l['id'],l['secret']);exits=[e for e in values['exits'] if e['id']==r['exit_id']]
        service_lifecycle.queue_network(c,l,{'exits':exits},'私有执行器接入停用',r['id']+':cancel')
        c.execute("UPDATE ingress_jobs SET cancelled=1,state='revoke-pending',receipt=NULL,checked=NULL,updated=? WHERE id=?",(stamp(),r['id']))
        h.event_audit(c,user,'ingress_cancel',r['id'])
    return {'job':safe(c.execute('SELECT * FROM ingress_jobs WHERE id=?',(r['id'],)).fetchone())}

def deliverable(c,exits):
    result=[]
    for e in exits:
        r=c.execute('SELECT * FROM ingress_jobs WHERE exit_id=?',(e['id'],)).fetchone()
        if not r:result.append(e);continue
        v=json.loads(r['receipt']) if r['receipt'] else None
        if not r['cancelled'] and r['checked'] and 0<=stamp()-r['checked']<FRESH_MS and v and v['enabled'] and v['effective'] and v['expires']>stamp() and v['accessState']=='active':
            result.append(dict(e,network=safe(r)))
    return result

def validate_receipt(row,value,now):
    if not isinstance(value,dict) or value.get('username')!=row['username'] or value.get('binding')!=row['binding'] or value.get('source')!='ingress-authoritative' or value.get('listener') is not True:fail('执行器身份或绑定不匹配')
    for key in ('revision','epoch','connections','measuredAt','expires'):
        if type(value.get(key)) is not int or value[key]<0:fail('执行器回执格式无效')
    if value['revision']<1 or value['epoch']<1 or abs(now-value['measuredAt'])>=10000:fail('执行器时间或版本无效')
    if row['remote_revision'] is not None and value['revision']<row['remote_revision']:fail('执行器版本回退')
    if type(value.get('enabled')) is not bool or type(value.get('effective')) is not bool or value.get('accessState') not in ('active','quota-exhausted','disabled-or-expired'):fail('执行器状态无效')
    usage=value.get('usage')
    if not isinstance(usage,dict) or not re.fullmatch(r'\d{4}-\d{2}',usage.get('period','')) or any(type(usage.get(k)) is not int or not 0<=usage[k]<=2**53-1 for k in ('uploadBytes','downloadBytes')):fail('执行器计量无效')
    # Explicit projection: never store arbitrary controller error/content fields.
    raw_policy=value.get('policy')
    if not isinstance(raw_policy,dict):fail('执行器条款格式无效')
    expected=execution_policy(dict(raw_policy,video='unspecified',downloads='unspecified'))
    out={k:value[k] for k in ('revision','epoch','connections','measuredAt','expires','enabled','effective','accessState')}
    out['policy']=expected;out['usage']={k:usage[k] for k in ('period','uploadBytes','downloadBytes')}
    out['diagnostics']=network_diagnostics.project(value.get('diagnostics'),now)
    return out

class Worker:
    """Single worker process; never runs inside an HTTP database transaction."""
    def __init__(self,connect,directory,config,rpc=control):
        self._connect=connect;self.directory=Path(directory);self.config=config;self.rpc=rpc
        self._cycle=threading.Lock();self._locks_guard=threading.Lock();self._locks={}

    @contextmanager
    def connect(self):
        # sqlite's context manager commits/rolls back but does not close. Each
        # concurrent job owns short-lived connections, never a shared handle.
        c=self._connect()
        try:
            with c:yield c
        finally:c.close()

    def read(self,c,ident):return c.execute('SELECT * FROM ingress_jobs WHERE id=?',(ident,)).fetchone()

    def desired(self,c,row):
        import client_authority,service_lifecycle
        l=c.execute('SELECT * FROM client_licenses WHERE id=?',(row['license_id'],)).fetchone()
        active=not row['cancelled'] and authorized(c,l) and not service_lifecycle.pending_network(c,l['id'])
        values=client_authority._open(self.directory,l['id'],l['secret'])
        if row['allocated'] and not any(e['id']==row['exit_id'] for e in values['exits']):active=False
        # A paid extension must have the same explicitly agreed execution terms.
        # Different future terms require a new assignment, never a silent override.
        now=int(time.time())
        for renewal in c.execute("SELECT o.id FROM orders o JOIN order_components x ON x.order_id=o.id WHERE o.renewal_of=? AND o.status IN ('paid','delivering','delivered','completed') AND x.kind='network' AND x.state='active' AND x.starts<=? AND x.expires>?",(l['order_id'],now,now)):
            if get_terms(c,renewal['id'])!=json.loads(row['policy']):active=False
        return l,values,active

    def revoke_intent(self,c,row):
        # Persist before IPC so a refund cannot be rejected as 'not started'
        # while a disable request is already in flight.
        now=stamp()
        import client_authority,service_lifecycle
        l=c.execute('SELECT * FROM client_licenses WHERE id=?',(row['license_id'],)).fetchone()
        values=client_authority._open(self.directory,l['id'],l['secret'])
        exits=[e for e in values['exits'] if e['id']==row['exit_id']]
        pending=c.execute("SELECT resources FROM upstream_tasks WHERE license_id=? AND kind='network' AND state NOT IN ('completed','cancelled')",(l['id'],)).fetchall()
        if exits and not any(any(r.get('id')==row['exit_id'] for r in json.loads(t['resources'])) for t in pending):
            service_lifecycle.queue_network(c,l,{'exits':exits},'入口租期、授权或配置失效：回收接入',row['id']+':auto-stop')
        c.execute("UPDATE ingress_jobs SET cancelled=1,state='revoke-pending',receipt=NULL,checked=NULL,updated=? WHERE id=?",(now,row['id']))
        for task in c.execute("SELECT * FROM upstream_tasks WHERE license_id=? AND kind='network' AND state IN ('pending','retry')",(row['license_id'],)).fetchall():
            if any(r.get('id')==row['exit_id'] for r in json.loads(task['resources'])):
                c.execute("UPDATE upstream_tasks SET state='working',attempts=attempts+1,version=version+1,updated=? WHERE id=?",(now//1000,task['id']))
                c.execute("INSERT INTO upstream_task_events(task_id,state,note,created) VALUES(?,'working','私有入口执行器开始核验并停用',?)",(task['id'],now//1000))

    def rpc_status(self,row):
        try:raw=self.rpc(self.config,{'action':'status','username':row['username']})
        except ControlError as e:
            if e.status==404:return None
            raise
        return validate_receipt(row,raw,stamp())

    def save_receipt(self,c,row,value,state):
        c.execute('UPDATE ingress_jobs SET state=?,receipt=?,checked=?,remote_revision=?,remote_epoch=?,updated=? WHERE id=?',
                  (state,packed(value),stamp(),value['revision'],value['epoch'],stamp(),row['id']))
        if state in ('active','quota-exhausted'):
            c.execute('SAVEPOINT network_notice')
            try:
                network_notices.record(c,row,value,stamp())
                c.execute('RELEASE SAVEPOINT network_notice')
            except Exception:
                c.execute('ROLLBACK TO SAVEPOINT network_notice');c.execute('RELEASE SAVEPOINT network_notice')
                # The next fresh receipt retries; inbox failure never disables access.

    def stop(self,row,value):
        with self.connect() as c:
            c.execute('BEGIN IMMEDIATE');self.revoke_intent(c,self.read(c,row['id']))
        if value is None:
            # An unknown previously allocated user may indicate controller data
            # loss; a 404 is not proof that all its old sessions were closed.
            with self.connect() as c:
                c.execute("UPDATE ingress_jobs SET state=?,updated=? WHERE id=?",('review-required' if row['allocated'] else 'stopped',stamp(),row['id']))
            return
        expected=execution_policy(json.loads(row['policy']))
        if value['policy']!=expected:
            raw=self.rpc(self.config,{'action':'put-user','user':{'username':row['username'],'binding':row['binding'],'expectedRevision':value['revision'],'enabled':False,'expires':min(stamp(),value['expires']),'policy':expected}})
            value=validate_receipt(row,raw,stamp())
        elif value['enabled']:
            raw=self.rpc(self.config,{'action':'disable','username':row['username']})
            value=validate_receipt(row,raw,stamp())
        if value['enabled']:fail('执行器未确认停用')
        with self.connect() as c:
            c.execute('BEGIN IMMEDIATE');self.save_receipt(c,row,value,'stopped' if value['connections']==0 else 'draining')
            self.complete_tasks(c)

    def complete_tasks(self,c):
        import client_authority,service_lifecycle
        now=stamp()
        for task in c.execute("SELECT * FROM upstream_tasks WHERE kind='network' AND state='working'").fetchall():
            resources=json.loads(task['resources']);verified=[]
            for resource in resources:
                r=c.execute('SELECT * FROM ingress_jobs WHERE exit_id=? AND license_id=?',(resource.get('id'),task['license_id'])).fetchone()
                if not r or r['state']!='stopped' or not r['receipt'] or not r['checked'] or not 0<=now-r['checked']<FRESH_MS:break
                v=json.loads(r['receipt'])
                if v['enabled'] or v['connections']!=0:break
                verified.append({'jobId':r['id'],'revision':v['revision'],'checkedAt':r['checked']})
            if not resources or len(verified)!=len(resources):continue
            l=c.execute('SELECT * FROM client_licenses WHERE id=?',(task['license_id'],)).fetchone()
            values=client_authority._open(self.directory,l['id'],l['secret'])
            remaining=[e for e in values['exits'] if e['id'] not in {r['id'] for r in resources}]
            if remaining!=values['exits']:
                values['exits']=remaining
                c.execute('UPDATE client_licenses SET secret=?,revision=revision+1 WHERE id=?',(client_authority._seal(self.directory,l['id'],values),l['id']))
            c.execute("UPDATE upstream_tasks SET state='completed',receipt=?,note='私有执行器确认停用且存量连接为零',version=version+1,updated=? WHERE id=?",(packed({'source':'pinned-mutual-tls' if 'control' in self.config else 'local-owner-unix-socket','verified':verified}),now//1000,task['id']))
            c.execute("INSERT INTO upstream_task_events(task_id,state,note,created) VALUES(?,'completed','执行器回执确认；非人工模拟完成',?)",(task['id'],now//1000))

    def allocate(self,c,row,l,values,value):
        import client_authority,service_lifecycle
        if row['allocated']:return
        if values['exits']:fail('分配期间已添加其他出口')
        cfg=self.config;password=client_authority._open(self.directory,row['id'],row['secret'])['password']
        entries=[{'server':cfg['server'],'port':cfg['port']}]+cfg.get('entries',[])
        proxies=[{'name':'固定出口入口' if i==0 else f'固定出口备用入口 {i}','type':'http',**entry,'tls':cfg['tls'],
                  'username':row['username'],'password':password,'skip-cert-verify':False,
                  **({'sni':cfg['sni']} if cfg.get('sni') else {})} for i,entry in enumerate(entries)]
        e={'id':row['exit_id'],'name':row['name'],'expectedIPv4':cfg['expectedIPv4'],'testOnly':cfg['server']=='127.0.0.1',
           'provider':{'proxies':proxies}}
        client_authority.validate_provider(e['provider']);service_lifecycle.check_new_exits(c,[e])
        # Do not mark source=managed: controller authentication and TCP metering
        # are not independent reputation or public-exit quality evidence.
        values['exits']=[e]
        c.execute('UPDATE client_licenses SET secret=?,revision=revision+1 WHERE id=?',(client_authority._seal(self.directory,l['id'],values),l['id']))
        c.execute('UPDATE ingress_jobs SET allocated=1 WHERE id=?',(row['id'],))

    def sync(self,ident):
        with self._locks_guard:lock=self._locks.setdefault(ident,threading.Lock())
        with lock:self._sync(ident)

    def _sync(self,ident):
        import client_authority,service_lifecycle
        with self.connect() as c:
            c.execute('BEGIN IMMEDIATE');row=self.read(c,ident)
            if row['config_hash']!=digest(self.config):
                c.execute("UPDATE ingress_jobs SET state='review-required',receipt=NULL,checked=NULL,updated=? WHERE id=?",(stamp(),ident));return
            l,values,active=self.desired(c,row)
            if not active:self.revoke_intent(c,row)
        value=self.rpc_status(row)
        with self.connect() as c:
            row=self.read(c,ident);l,values,active=self.desired(c,row)
        if not active:self.stop(row,value);return
        if (value is None and row['allocated']) or (value and (not value['enabled'] or (row['remote_epoch'] is not None and value['epoch']!=row['remote_epoch']))):
            self.stop(row,value);return
        expected=execution_policy(json.loads(row['policy']))
        if value and value['policy']!=expected:
            self.stop(row,value);return
        with self.connect() as c:end=service_lifecycle.network_end(c,l['order_id'])
        expires=min(stamp()+LEASE_MS,end*1000,l['expires']*1000 if l['expires'] else 2**53-1)
        if value is None or value['expires']<stamp()+60000 or value['expires']>expires or value['policy']!=expected:
            user={'username':row['username'],'binding':row['binding'],'enabled':True,'expires':expires,'policy':expected,'expectedRevision':value['revision'] if value else 0}
            if value is None:user['password']=client_authority._open(self.directory,row['id'],row['secret'])['password']
            value=validate_receipt(row,self.rpc(self.config,{'action':'put-user','user':user}),stamp())
            if not value['enabled'] or not value['effective'] or value['expires']!=expires or value['policy']!=expected:fail('执行器未确认开通条款')
        try:
            with self.connect() as c:
                c.execute('BEGIN IMMEDIATE');row=self.read(c,ident);l,values,active=self.desired(c,row)
                if active:
                    self.allocate(c,row,l,values,value)
                    self.save_receipt(c,row,value,'quota-exhausted' if value['accessState']=='quota-exhausted' else 'active')
            if not active:self.stop(row,value)
        except Exception:
            self.stop(row,value);raise

    def run_once(self):
        # The process-level worker lock remains authoritative. This also prevents
        # overlapping cycles within one process; at most six RPC jobs are active.
        if not self._cycle.acquire(blocking=False):return
        try:
            with self.connect() as c:pending={r['id'] for r in c.execute('SELECT id FROM ingress_jobs')}
            def next_id():
                ranked=[]
                with self.connect() as c:
                    for ident in pending:
                        row=self.read(c,ident)
                        try:
                            _,_,active=self.desired(c,row)
                            receipt=json.loads(row['receipt']) if row['receipt'] else {}
                            rank=(1 if active else 0,receipt.get('expires') or float('inf'),row['created'],ident)
                        except Exception:rank=(0,0,0,ident)
                        ranked.append(rank)
                ident=min(ranked)[-1];pending.remove(ident);return ident
            def attempt(ident):
                try:self.sync(ident);return False
                except Exception as error:
                    # Keep exception text and IPC credentials out of logs/history.
                    with self.connect() as c:
                        c.execute("UPDATE ingress_jobs SET state=CASE WHEN cancelled=1 THEN 'revoke-pending' ELSE 'pending' END,receipt=NULL,checked=NULL,updated=? WHERE id=?",(stamp(),ident))
                    status=getattr(error,'status',None)
                    return isinstance(error,ControlError) and (status is None or status in (401,403,429) or status>=500)
            with ThreadPoolExecutor(max_workers=6,thread_name_prefix='ingress') as pool:
                active=set();unavailable=False
                while pending or active:
                    while pending and len(active)<6 and not unavailable:active.add(pool.submit(attempt,next_id()))
                    if not active:break
                    done,active=wait(active,return_when=FIRST_COMPLETED)
                    for future in done:unavailable=future.result() or unavailable
                    # On controller failure finish in-flight jobs, but don't
                    # multiply a five-second outage by the full customer count.
        finally:self._cycle.release()

def device_status(c,device,license,directory,nonce):
    """Display-only snapshot: intentionally independent of the connectable pool."""
    import client_authority,client_login,service_lifecycle
    client_login.authenticated(c,device,license)
    nonce=client_authority._nonce(nonce);now=stamp();items=[]
    end=service_lifecycle.network_end(c,license['order_id'])
    stopped=service_lifecycle.pending_network(c,license['id']) or service_lifecycle.blocked(c,license['order_id'],'network')
    def entitlement(cancelled=False):return 'revoked' if cancelled or stopped else 'expired' if end==0 else 'active'
    rows=c.execute('SELECT * FROM ingress_jobs WHERE license_id=? ORDER BY created DESC LIMIT 50',(license['id'],)).fetchall()
    for row in rows:
        value=safe(row)
        items.append({k:value[k] for k in ('id','name','state','policy','authority','checkedAt','usage','connections','enabled','leaseExpiresAt','diagnostics')} |
                     {'expectedIPv4':None,'testOnly':None,'entitlement':entitlement(bool(row['cancelled']))})
    values=client_authority._open(directory,license['id'],license['secret'])
    known={r['exit_id'] for r in c.execute('SELECT exit_id FROM ingress_jobs WHERE license_id=?',(license['id'],))}
    for e in values['exits']:
        if e['id'] in known or len(items)>=50:continue
        items.append({'id':e['id'],'name':e['name'],'expectedIPv4':e['expectedIPv4'],'testOnly':e['testOnly'],
                      'entitlement':entitlement(),'state':'not-connected','policy':get_terms(c,license['order_id']),
                      'authority':'not-connected','checkedAt':None,'usage':None,'connections':None,'enabled':None,'leaseExpiresAt':None,'diagnostics':network_diagnostics.project(None,now)})
    # Controller jobs deliberately do not infer public IPv4 from local socket
    # reachability. Attach only the previously registered, device-owned address.
    by_id={r['id']:r['exit_id'] for r in rows}
    for item in items:
        e=next((e for e in values['exits'] if e['id']==by_id.get(item['id'])),None)
        if e:item.update(expectedIPv4=e['expectedIPv4'],testOnly=e['testOnly'])
    return client_authority.signed(directory,{'schema':1,'topic':'device-network','mode':client_authority.MODE,
        'deviceId':device['id'],'licenseId':license['id'],'nonce':nonce,'issuedAt':now,'expiresAt':now+30000,'items':items})
