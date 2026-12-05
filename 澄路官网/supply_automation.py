"""Durable supply queue. Browser side effects are never automatically retried."""
import hashlib,hmac,json,secrets,time
import registration
from operations import OpsError,txt

ACTIVE=('waiting_mailbox','queued','running')
HEALTH={'alive','login_required','restricted','unknown','unsupported'}

def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS supply_tasks(id TEXT PRIMARY KEY,account_id TEXT NOT NULL REFERENCES account_inventory(id),kind TEXT NOT NULL,status TEXT NOT NULL,account_version INTEGER NOT NULL,job_id TEXT NOT NULL DEFAULT '',profile_id TEXT NOT NULL DEFAULT '',worker_id TEXT NOT NULL DEFAULT '',token_hash TEXT NOT NULL DEFAULT '',lease_until INTEGER NOT NULL DEFAULT 0,result_hash TEXT NOT NULL DEFAULT '',note TEXT NOT NULL DEFAULT '',created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS supply_requests(request_key TEXT PRIMARY KEY,fingerprint TEXT NOT NULL,task_ids TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS supply_schedules(batch_id TEXT PRIMARY KEY REFERENCES mailbox_batches(id),hours INTEGER NOT NULL,next_at INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS supply_workers(id TEXT PRIMARY KEY,last_seen INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS account_health(account_id TEXT PRIMARY KEY REFERENCES account_inventory(id),outcome TEXT NOT NULL,note TEXT NOT NULL,checked_at INTEGER NOT NULL,task_id TEXT NOT NULL);
    ''')

def listing(c):
    now=int(time.time())
    rows=[dict(r) for r in c.execute('SELECT t.id,t.account_id,a.email,t.kind,t.status,t.note,t.worker_id,t.created_at,t.updated_at,t.lease_until FROM supply_tasks t JOIN account_inventory a ON a.id=t.account_id ORDER BY t.created_at DESC,t.rowid DESC LIMIT 200')]
    for r in rows:
        if r['status']=='running' and r['lease_until']<now:r.update(status='needs_action',note='执行器失联，结果未知；先恢复执行器回传结果，不自动重复注册')
    return {'tasks':rows,'workers':[dict(r) for r in c.execute('SELECT * FROM supply_workers')],'server_time':now,'schedules':[dict(r) for r in c.execute('SELECT * FROM supply_schedules')]}

def enqueue(c,user,d,h):
    kind=txt(d,'kind',20);batch=txt(d,'batch_id',50);key=txt(d,'request_key',80)
    if kind not in ('register','health'):raise OpsError('不支持的任务类型')
    fp=json.dumps([batch,kind]);old=c.execute('SELECT * FROM supply_requests WHERE request_key=?',(key,)).fetchone()
    if old:
        if old['fingerprint']!=fp:raise OpsError('请求编号已用于其他操作',409)
        return {'ok':True,'task_ids':json.loads(old['task_ids'])}
    rows=c.execute('SELECT * FROM account_inventory WHERE batch_id=?',(batch,)).fetchall()
    if not rows:raise OpsError('批次不存在或为空',404)
    if kind=='register' and d.get('prepare_mailbox') is True:
        import mailbox_jobs
        mailbox_jobs.enqueue(c,user,dict(d,request_key='supply-'+key),h)
    now=int(time.time());ids=[]
    for a in rows:
        allowed=('mailbox_pending','platform_pending') if kind=='register' else ('registered_pending_subscription','ready','assigned')
        if a['status'] not in allowed:continue
        old=c.execute("SELECT id,status FROM supply_tasks WHERE account_id=? AND status IN ('waiting_mailbox','queued','running')",(a['id'],)).fetchone()
        if old:ids.append(old['id']);continue
        ident='ST'+secrets.token_hex(12);state='waiting_mailbox' if a['status']=='mailbox_pending' else 'queued'
        c.execute('INSERT INTO supply_tasks(id,account_id,kind,status,account_version,created_at,updated_at) VALUES(?,?,?,?,?,?,?)',(ident,a['id'],kind,state,a['version'],now,now));ids.append(ident)
    if not ids:raise OpsError('没有符合条件的账号；注册需先准备邮箱，检查需先完成注册',409)
    c.execute('INSERT INTO supply_requests VALUES(?,?,?)',(key,fp,json.dumps(ids)));h.event_audit(c,user,'supply_'+kind+'_queued',batch)
    return {'ok':True,'task_ids':ids}

def claim(c,user,d,h):
    worker=txt(d,'worker_id',80);now=int(time.time())
    c.execute('INSERT INTO supply_workers VALUES(?,?) ON CONFLICT(id) DO UPDATE SET last_seen=excluded.last_seen',(worker,now))
    for schedule in c.execute('SELECT * FROM supply_schedules WHERE hours>0 AND next_at<=?',(now,)).fetchall():
        eligible=c.execute("SELECT 1 FROM account_inventory WHERE batch_id=? AND status IN ('registered_pending_subscription','ready','assigned')",(schedule['batch_id'],)).fetchone()
        if eligible:enqueue(c,user,{'batch_id':schedule['batch_id'],'kind':'health','request_key':'scheduled-'+schedule['batch_id']+'-'+str(schedule['next_at'])},h)
        c.execute('UPDATE supply_schedules SET next_at=? WHERE batch_id=?',(now+schedule['hours']*3600,schedule['batch_id']))
    # Expired leases stay running and cannot be claimed by a second worker.
    for t in c.execute("SELECT * FROM supply_tasks WHERE status IN ('waiting_mailbox','queued') ORDER BY created_at,rowid").fetchall():
        a=c.execute('SELECT * FROM account_inventory WHERE id=?',(t['account_id'],)).fetchone()
        if t['status']=='waiting_mailbox' and a['status']=='mailbox_pending':continue
        allowed=('platform_pending',) if t['kind']=='register' else ('registered_pending_subscription','ready','assigned')
        if a['status'] not in allowed:
            c.execute("UPDATE supply_tasks SET status='cancelled',note='账号状态已变化，未执行',updated_at=? WHERE id=?",(now,t['id']));h.event_audit(c,user,'supply_cancelled',t['id']);continue
        job_id=''
        if t['kind']=='register':
            jobs=registration.export_jobs(c,user,{'batch_id':a['batch_id']},h)['jobs'];job_id=next(j['job_id'] for j in jobs if j['account_id']==a['id'])
        first=c.execute('SELECT id FROM registration_jobs WHERE account_id=? ORDER BY created_at,rowid LIMIT 1',(a['id'],)).fetchone()
        profile=first['id'] if first else a['id'];token=secrets.token_urlsafe(32)
        c.execute("UPDATE supply_tasks SET status='running',worker_id=?,token_hash=?,lease_until=?,account_version=?,job_id=?,profile_id=?,updated_at=? WHERE id=?",(worker,hashlib.sha256(token.encode()).hexdigest(),now+600,a['version'],job_id,profile,now,t['id']))
        h.event_audit(c,user,'supply_claimed',t['id'])
        return {'task':{'id':t['id'],'kind':t['kind'],'token':token,'profile_id':profile,'job':{'job_id':job_id,'account_id':a['id'],'email':a['email'],'product_id':a['product_id'],'start_url':registration.OFFICIAL[a['product_id']]}}}
    return {'task':None}

def complete(c,user,d,h,directory):
    ident=txt(d,'id',50);token=txt(d,'token',100);r=c.execute('SELECT * FROM supply_tasks WHERE id=?',(ident,)).fetchone()
    if not r or not hmac.compare_digest(r['token_hash'],hashlib.sha256(token.encode()).hexdigest()):raise OpsError('任务领取凭据不匹配',403)
    result=d.get('result')
    if not isinstance(result,dict):raise OpsError('结果格式错误')
    import account_vault
    digest=hmac.new(account_vault.read_key(directory),json.dumps(result,sort_keys=True,ensure_ascii=False).encode(),hashlib.sha256).hexdigest()
    if r['result_hash']:
        if r['result_hash']==digest:return {'ok':True,'duplicate':True}
        raise OpsError('任务已有不同结果',409)
    if r['status']!='running':raise OpsError('任务已结束',409)
    a=c.execute('SELECT * FROM account_inventory WHERE id=?',(r['account_id'],)).fetchone()
    if a['version']!=r['account_version']:raise OpsError('账号已被修改，保留本地报告并人工核对',409)
    note=txt(result,'note',1000);outcome=txt(result,'outcome',30)
    # Free text must not become an accidental credential store.
    import re
    if re.search(r'sk-ant-sid|https?://|sessionkey|password\s*[:=]',note,re.I):raise OpsError('检查说明不能包含链接或凭据')
    if r['kind']=='register':
        if result.get('job_id')!=r['job_id'] or result.get('email')!=a['email'] or result.get('product_id')!=a['product_id']:raise OpsError('结果与领取任务不匹配',409)
        registration.import_results(c,user,{'format':1,'results':[result],'credentials_confirmed':True},h,directory)
        state='succeeded' if outcome=='registered' else outcome
    else:
        if outcome not in HEALTH:raise OpsError('不支持的存活结果')
        if set(result)-{'outcome','note'}:raise OpsError('检查结果仅接受状态和说明')
        c.execute('INSERT INTO account_health VALUES(?,?,?,?,?) ON CONFLICT(account_id) DO UPDATE SET outcome=excluded.outcome,note=excluded.note,checked_at=excluded.checked_at,task_id=excluded.task_id',(a['id'],outcome,note,int(time.time()),ident))
        state='succeeded' if outcome=='alive' else 'needs_action'
    c.execute('UPDATE supply_tasks SET status=?,note=?,result_hash=?,updated_at=? WHERE id=?',(state,note,digest,int(time.time()),ident));h.event_audit(c,user,'supply_completed',ident)
    return {'ok':True}

def cancel(c,user,d,h):
    ident=txt(d,'id',50);r=c.execute('SELECT * FROM supply_tasks WHERE id=?',(ident,)).fetchone()
    if not r:raise OpsError('任务不存在',404)
    if r['status'] not in ('queued','waiting_mailbox'):raise OpsError('只能取消未执行任务；执行器失联需先核对本地报告',409)
    c.execute("UPDATE supply_tasks SET status='cancelled',note='管理员取消',updated_at=? WHERE id=?",(int(time.time()),ident));h.event_audit(c,user,'supply_cancelled',ident)
    return {'ok':True}


def schedule(c,user,d,h):
    batch=txt(d,'batch_id',50);hours=d.get('hours')
    if type(hours) is not int or hours not in (0,6,24):raise OpsError('检查间隔支持关闭、6 小时或 24 小时')
    if not c.execute('SELECT 1 FROM mailbox_batches WHERE id=?',(batch,)).fetchone():raise OpsError('批次不存在',404)
    c.execute('INSERT INTO supply_schedules VALUES(?,?,?) ON CONFLICT(batch_id) DO UPDATE SET hours=excluded.hours,next_at=excluded.next_at',(batch,hours,int(time.time())))
    h.event_audit(c,user,'supply_schedule_updated',batch);return {'ok':True}

def resolve(c,user,d,h):
    ident=txt(d,'id',50);note=txt(d,'note',500);now=int(time.time())
    t=c.execute('SELECT * FROM supply_tasks WHERE id=?',(ident,)).fetchone()
    if not t or t['status']!='running' or t['lease_until']>=now:raise OpsError('只允许核对超时且未回传的任务',409)
    if d.get('confirmed') is not True:raise OpsError('请先停止旧执行器并核对平台与本地日志')
    if any(x in note.lower() for x in ('http','session','password','sk-')):raise OpsError('核对说明不要包含链接或凭据')
    c.execute("UPDATE supply_tasks SET status='needs_action',note=?,updated_at=? WHERE id=?",('管理员已核对中断：'+note,now,ident))
    h.event_audit(c,user,'supply_interruption_resolved',ident);return {'ok':True}
