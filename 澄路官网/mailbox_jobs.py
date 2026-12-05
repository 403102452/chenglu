"""Durable mailbox queue. One worker per database, no automatic uncertain retries."""
import fcntl,hashlib,json,os,re,secrets,threading,time
from pathlib import Path
import integration_config
from cloudflare_mail import RoutingError
from operations import OpsError

def now():return int(time.time())
def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS mailbox_jobs(
      id TEXT PRIMARY KEY,batch_id TEXT NOT NULL REFERENCES mailbox_batches(id),
      actor_id TEXT NOT NULL REFERENCES users(id),request_key TEXT NOT NULL,
      state TEXT NOT NULL CHECK(state IN ('queued','running','completed','needs_review','interrupted','cancelled')),
      scope TEXT NOT NULL,total INTEGER NOT NULL,processed INTEGER NOT NULL DEFAULT 0,
      created INTEGER NOT NULL,updated INTEGER NOT NULL,note TEXT NOT NULL DEFAULT '',
      cancel_requested INTEGER NOT NULL DEFAULT 0,UNIQUE(actor_id,request_key));
    CREATE UNIQUE INDEX IF NOT EXISTS mailbox_one_active_batch ON mailbox_jobs(batch_id) WHERE state IN ('queued','running');
    ''')

def configuration():
    section=integration_config.load().get('mail',{})
    if section.get('provider')=='cloudflare':
        for key in ('domain','zone_id','api_key_file','forward_to'):
            if not isinstance(section.get(key),str) or not section[key].strip():raise OpsError('Cloudflare 接入尚未完成，请查看接入状态',409)
        if not re.fullmatch(r'[a-f0-9]{32}',section['zone_id']) or not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',section['forward_to']):raise OpsError('Cloudflare Zone ID 或转发目标格式不正确',409)
        key=integration_config.secret(section['api_key_file'])
        if not key:raise OpsError('Cloudflare 只读令牌尚未填写',409)
        return section,key
    if section.get('provider')!='migadu':raise OpsError('请先配置 Migadu 邮箱服务',409)
    for key in ('domain','user','api_key_file','recovery_email'):
        if not isinstance(section.get(key),str) or not section[key].strip():raise OpsError('邮箱接入尚未完成，请查看接入状态',409)
    if not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',section['recovery_email']):raise OpsError('邮箱设密邀请的收件地址未配置正确',409)
    key=integration_config.secret(section['api_key_file'])
    if not key:raise OpsError('邮箱 API Key 尚未填写',409)
    return section,key

def scope(section):
    if section.get('provider')=='cloudflare':return hashlib.sha256(json.dumps({k:section[k] for k in ('provider','domain','zone_id','forward_to','api_key_file')},sort_keys=True).encode()).hexdigest()
    return hashlib.sha256(json.dumps({k:section[k] for k in ('domain','user','recovery_email')},sort_keys=True).encode()).hexdigest()

def public(row):return {k:row[k] for k in ('id','batch_id','state','total','processed','created','updated','note','cancel_requested')}

def listing(c):
    return {'mailbox_jobs':[public(r) for r in c.execute('SELECT * FROM mailbox_jobs ORDER BY created DESC,rowid DESC LIMIT 100')],
            'mailbox_job_counts':{r['state']:r['n'] for r in c.execute('SELECT state,COUNT(*) AS n FROM mailbox_jobs GROUP BY state')}}

def preview(c,batch_id):
    if not isinstance(batch_id,str) or not re.fullmatch(r'B[a-f0-9]{20}',batch_id):raise OpsError('批次编号无效')
    batch=c.execute('SELECT * FROM mailbox_batches WHERE id=?',(batch_id,)).fetchone()
    if not batch:raise OpsError('批次不存在',404)
    section,_=configuration()
    if batch['domain']!=section['domain']:raise OpsError('批次域名与当前邮箱服务配置不一致',409)
    pending=c.execute("SELECT COUNT(*) FROM account_inventory WHERE batch_id=? AND status='mailbox_pending'",(batch_id,)).fetchone()[0]
    return {'batch_id':batch_id,'domain':batch['domain'],'pending':pending,'provider':section['provider'],'recovery_email':section.get('recovery_email',''),'forward_to':section.get('forward_to',''),'scope':scope(section)}

def enqueue(c,user,data,h):
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    ident=data.get('batch_id');key=data.get('request_key')
    if not isinstance(key,str) or not 8<=len(key)<=100:raise OpsError('任务请求编号无效')
    old=c.execute('SELECT * FROM mailbox_jobs WHERE actor_id=? AND request_key=?',(user['id'],key)).fetchone()
    if old:
        if old['batch_id']!=ident:raise OpsError('此请求编号已用于其他批次',409)
        return {'job':public(old)}
    p=preview(c,ident)
    if p['provider']=='cloudflare':
        if data.get('confirm_routing') is not True:raise OpsError('请确认地址使用所示转发收件箱')
    elif data.get('send_invitations') is not True:raise OpsError('请确认向所示恢复邮箱发送设密邀请')
    if data.get('scope')!=p['scope']:raise OpsError('邮箱配置已变化，请重新核对创建信息',409)
    if not p['pending']:raise OpsError('本批次没有待创建邮箱',409)
    active=c.execute("SELECT * FROM mailbox_jobs WHERE batch_id=? AND state IN ('queued','running')",(ident,)).fetchone()
    if active:return {'job':public(active)}
    if c.execute("SELECT COUNT(*) FROM mailbox_jobs WHERE state IN ('queued','running')").fetchone()[0]>=20:raise OpsError('待处理批次较多，请稍后提交',429)
    job='MJ'+secrets.token_hex(12)
    c.execute('INSERT INTO mailbox_jobs(id,batch_id,actor_id,request_key,state,scope,total,created,updated,note) VALUES(?,?,?,?,?,?,?,?,?,?)',(job,ident,user['id'],key,'queued',p['scope'],p['pending'],now(),now(),'等待后台执行'))
    h.event_audit(c,user,'mailbox_job_queued',job)
    return {'job':public(c.execute('SELECT * FROM mailbox_jobs WHERE id=?',(job,)).fetchone())}

def cancel(c,user,ident,h):
    r=c.execute('SELECT * FROM mailbox_jobs WHERE id=?',(ident,)).fetchone()
    if not r:raise OpsError('任务不存在',404)
    if r['state'] in ('queued','running'):
        state='cancelled' if r['state']=='queued' else 'running'
        note='已取消等待任务' if state=='cancelled' else '停止请求已记录，当前邮箱请求核对完成后停止'
        c.execute('UPDATE mailbox_jobs SET cancel_requested=1,state=?,note=?,updated=? WHERE id=?',(state,note,now(),ident));h.event_audit(c,user,'mailbox_job_stop_requested',ident)
    return {'job':public(c.execute('SELECT * FROM mailbox_jobs WHERE id=?',(ident,)).fetchone())}

class Worker:
    def __init__(self,connect,data_dir,provider_factory=None,delay=1):
        self.connect=connect;self.data_dir=Path(data_dir);self.provider_factory=provider_factory;self.delay=delay
        self.stop_event=threading.Event();self.thread=None;self.lock=None
    def start(self):
        self.data_dir.mkdir(parents=True,exist_ok=True,mode=0o700)
        fd=os.open(self.data_dir/'mailbox-worker.lock',os.O_CREAT|os.O_RDWR,0o600)
        self.lock=os.fdopen(fd,'w')
        try:fcntl.flock(self.lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:self.lock.close();self.lock=None;return False
        self.recover()
        self.thread=threading.Thread(target=self.loop,name='mailbox-worker',daemon=True);self.thread.start();return True
    def recover(self):
        with self.connect() as c:
            c.execute("UPDATE mailbox_jobs SET state='interrupted',updated=?,note='服务中断；请核对后重新执行，系统会先查询既有邮箱' WHERE state='running'",(now(),))
    def stop(self):
        self.stop_event.set()
        if self.thread:self.thread.join(timeout=2)
        # Keep the OS lock until an in-flight provider operation finishes.
        if not self.thread or not self.thread.is_alive():self.release()
    def release(self):
        if self.lock:self.lock.close();self.lock=None
    def loop(self):
        try:
            while not self.stop_event.is_set():
                if not self.run_one():self.stop_event.wait(1)
        except Exception:
            # Database failures must not result in blind replay of provider writes.
            self.stop_event.set()
        finally:self.release()
    def run_one(self):
        from scripts.provision_mailboxes import Migadu,ProviderError,run_batch
        with self.connect() as c:
            c.execute('BEGIN IMMEDIATE')
            row=c.execute("SELECT * FROM mailbox_jobs WHERE state='queued' ORDER BY created,rowid LIMIT 1").fetchone()
            if not row:return False
            job=dict(row);c.execute("UPDATE mailbox_jobs SET state='running',updated=?,note='正在核对域名与现有邮箱' WHERE id=?",(now(),job['id']))
        def cancelled():
            with self.connect() as c:r=c.execute('SELECT cancel_requested FROM mailbox_jobs WHERE id=?',(job['id'],)).fetchone()
            return self.stop_event.is_set() or not r or bool(r[0])
        def progress(results):
            done=sum(r['status']=='mailbox_created' for r in results)
            with self.connect() as c:c.execute('UPDATE mailbox_jobs SET processed=?,updated=?,note=? WHERE id=?',(done,now(),'已核对 '+str(done)+' 个邮箱',job['id']))
        try:
            section,key=configuration()
            if scope(section)!=job['scope']:raise ProviderError('邮箱配置已变化，未执行；请重新核对后提交')
            if section['provider']=='cloudflare':
                from cloudflare_mail import Cloudflare
                provider=(self.provider_factory or Cloudflare)(section,key)
            else:provider=(self.provider_factory or Migadu)(section['user'],key)
            result=run_batch(self.connect,job['batch_id'],provider,section.get('recovery_email',''),True,self.delay,should_stop=cancelled,on_progress=progress)
            failed=next((r for r in result['results'] if r['status']=='needs_review'),None)
            if failed:state,note='needs_review',failed['error']
            elif result.get('stopped'):state,note=('interrupted','服务停止，未执行部分可重新提交') if self.stop_event.is_set() else ('cancelled','已停止；已创建邮箱保留，未创建部分可重新提交')
            elif sum(r['status']=='mailbox_created' for r in result['results'])!=job['total']:state,note='needs_review','排队期间账号记录发生变化，请核对批次实际状态'
            else:state,note='completed','邮箱已核对完成；待实际收信与平台注册验证'
        except (ProviderError,RoutingError,integration_config.ConfigError,OpsError):state,note='needs_review','邮箱接入、配置或服务商请求未通过，请核对配置和服务商后台后重试'
        except Exception:state,note='needs_review','后台执行异常，未自动重试；请核对批次与服务商结果'
        with self.connect() as c:
            c.execute('UPDATE mailbox_jobs SET state=?,note=?,updated=? WHERE id=?',(state,note,now(),job['id']))
            c.execute('INSERT INTO audit(actor_id,action,target,created_at) VALUES(?,?,?,?)',(job['actor_id'],'mailbox_job_'+state,job['id'],now()))
        return True
