"""Export/import portable official-signup jobs for an operator-owned browser environment."""
import json,secrets,time,ipaddress,datetime,hashlib,hmac,re
from operations import OpsError,txt
OFFICIAL={'claude':'https://claude.ai/','gpt':'https://chatgpt.com/auth/login','antigravity':'https://accounts.google.com/signup','muse':'https://muse.ai/'}
def initialize(c):
    c.execute('CREATE TABLE IF NOT EXISTS registration_jobs(id TEXT PRIMARY KEY,account_id TEXT NOT NULL REFERENCES account_inventory(id),account_version INTEGER NOT NULL,status TEXT NOT NULL,created_at INTEGER NOT NULL)')
    columns={r[1] for r in c.execute('PRAGMA table_info(account_inventory)')}
    for name in ('registration_ip','registered_at'):
        if name not in columns:c.execute('ALTER TABLE account_inventory ADD COLUMN '+name+" TEXT NOT NULL DEFAULT ''")

def has_credentials(data):
    return isinstance(data.get('results'),list) and any(isinstance(r,dict) and 'credentials' in r for r in data['results'])

def details(item):
    ip=item.get('registration_ip','');stamp=item.get('registered_at','')
    if not isinstance(ip,str) or not isinstance(stamp,str):raise OpsError('注册 IP 和注册时间格式不正确')
    if ip:
        try:ip=str(ipaddress.ip_address(ip))
        except ValueError:raise OpsError('注册 IP 必须为 IPv4 或 IPv6 地址')
    if stamp:
        try:
            parsed=datetime.datetime.fromisoformat(stamp.replace('Z','+00:00'))
            if parsed.tzinfo is None:raise ValueError()
            if parsed.timestamp()>time.time()+300:raise ValueError()
            stamp=parsed.isoformat()
        except (ValueError,OverflowError):raise OpsError('注册时间须为带时区的 ISO 时间，且不能在未来；未知时区请留空')
    return ip,stamp
def export_jobs(c,user,d,h):
    batch=txt(d,'batch_id',50)
    if not c.execute('SELECT 1 FROM mailbox_batches WHERE id=?',(batch,)).fetchone():raise OpsError('批次不存在',404)
    jobs=[]
    for a in c.execute("SELECT * FROM account_inventory WHERE batch_id=? AND status='platform_pending' ORDER BY id",(batch,)).fetchall():
        old=c.execute("SELECT * FROM registration_jobs WHERE account_id=? AND account_version=? AND status='exported'",(a['id'],a['version'])).fetchone()
        ident=old['id'] if old else 'RJ'+secrets.token_hex(12)
        if not old:c.execute('INSERT INTO registration_jobs VALUES(?,?,?,?,?)',(ident,a['id'],a['version'],'exported',int(time.time())))
        jobs.append({'job_id':ident,'account_id':a['id'],'email':a['email'],'product_id':a['product_id'],'start_url':OFFICIAL[a['product_id']]})
    h.event_audit(c,user,'registration_export',batch)
    return {'format':1,'batch_id':batch,'jobs':jobs,'note':'在独立环境运行官方注册助手；注册成功后仍需人工充值和权益验收'}
def import_results(c,user,d,h,directory=None):
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    rows=d.get('results')
    if d.get('format')!=1 or not isinstance(rows,list) or not 1<=len(rows)<=100:raise OpsError('结果文件格式或数量不正确')
    seen=set();changed=0
    for item in rows:
        if not isinstance(item,dict):raise OpsError('结果格式错误')
        if any(k in item for k in ('session_key','pickup_url','platform_password','mailbox_password')):raise OpsError('敏感字段必须放入 credentials 对象，不能作为普通注册信息保存')
        jid=txt(item,'job_id',60);email=txt(item,'email',254);product=txt(item,'product_id',30);outcome=txt(item,'outcome',30);note=txt(item,'note',1000)
        if re.search(r'sk-ant-sid|[?&]key=',note,re.I):raise OpsError('结果说明中不能填写会话凭据或带密钥的链接')
        ip,stamp=details(item);credentials=item.get('credentials')
        if 'credentials' in item:
            if not isinstance(credentials,dict) or not credentials or set(credentials)-{'platform_password','mailbox_password','session_key','pickup_url','instructions'}:raise OpsError('credentials 仅支持指定的敏感字段')
            if outcome!='registered' or d.get('credentials_confirmed') is not True or directory is None:raise OpsError('含凭据结果须确认归属，且必须为已注册状态')
        if jid in seen:raise OpsError('结果中包含重复任务')
        seen.add(jid)
        if outcome not in ('registered','needs_action','failed'):raise OpsError('注册结果状态不支持')
        r=c.execute('SELECT j.*,a.email,a.product_id,a.version,a.status AS account_status FROM registration_jobs j JOIN account_inventory a ON a.id=j.account_id WHERE j.id=?',(jid,)).fetchone()
        if not r or r['email']!=email or r['product_id']!=product:raise OpsError('结果与原注册任务不匹配',409)
        result_signature=json.dumps([outcome,note],ensure_ascii=False,separators=(',',':'))
        if credentials or ip or stamp:
            signature_data=json.dumps([outcome,note,ip,stamp,credentials],ensure_ascii=False,sort_keys=True,separators=(',',':')).encode()
            if credentials:
                import account_vault
                result_signature='v2:'+hmac.new(account_vault.read_key(directory),signature_data,hashlib.sha256).hexdigest()
            else:result_signature='v2:'+hashlib.sha256(signature_data).hexdigest()
        if r['status']!='exported':
            if r['status']==result_signature:continue
            raise OpsError('任务结果已导入且内容不同',409)
        if r['version']!=r['account_version'] or r['account_status']!='platform_pending':raise OpsError('库存记录已变化，请刷新后核实再登记',409)
        state='registered_pending_subscription' if outcome=='registered' else 'platform_pending'
        c.execute('UPDATE account_inventory SET status=?,evidence=?,registration_ip=?,registered_at=?,version=version+1 WHERE id=?',(state,'注册环境报告（未独立验证）：'+note,ip,stamp,r['account_id']))
        if credentials:
            import account_vault
            if account_vault.metadata(c,r['account_id']):raise OpsError('该账号已有凭据，请在库存中核对更新，禁止导入覆盖',409)
            account_vault.save(c,user,dict(credentials,id=r['account_id'],version=0,confirmed=True),directory,h)
        c.execute('UPDATE registration_jobs SET status=? WHERE id=?',(result_signature,jid))
        c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(r['account_id'],'registration_'+outcome,note,int(time.time())))
        h.event_audit(c,user,'registration_'+outcome,r['account_id']);changed+=1
    return {'ok':True,'imported':changed}
