"""Owner-scoped durable quota notices; independent of ticket message cursors."""
import datetime,uuid
from operations import OpsError

def initialize(c):
    c.execute('''CREATE TABLE IF NOT EXISTS network_notices(
      sequence INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT UNIQUE NOT NULL,
      user_id TEXT NOT NULL REFERENCES users(id),job_id TEXT NOT NULL REFERENCES ingress_jobs(id),
      period TEXT NOT NULL,quota_bytes INTEGER NOT NULL,overage TEXT NOT NULL,
      created INTEGER NOT NULL,UNIQUE(job_id,period,quota_bytes,overage))''')

def record(c,row,value,now):
    p=value['policy'];u=value['usage']
    period=datetime.datetime.fromtimestamp(now/1000,datetime.timezone.utc).strftime('%Y-%m')
    if row['cancelled'] or not value['enabled'] or not value['effective'] or type(p.get('monthlyBytes')) is not int or p['monthlyBytes']<1 or p['overage'] not in ('notify','suspend') or u['period']!=period or abs(now-value['measuredAt'])>=10000:return
    if any(type(u.get(k)) is not int or u[k]<0 for k in ('uploadBytes','downloadBytes')) or u['uploadBytes']+u['downloadBytes']<p['monthlyBytes']:return
    owner=c.execute('SELECT user_id FROM client_licenses WHERE id=?',(row['license_id'],)).fetchone()
    if not owner:return
    c.execute('INSERT OR IGNORE INTO network_notices(id,user_id,job_id,period,quota_bytes,overage,created) VALUES(?,?,?,?,?,?,?)',
              (str(uuid.uuid4()),owner['user_id'],row['id'],period,p['monthlyBytes'],p['overage'],now))

def feed(c,owner,after=None):
    if after is not None and (type(after) is not int or not 0<=after<=2**53-1):raise OpsError('网络通知游标无效')
    latest=c.execute('SELECT COALESCE(MAX(sequence),0) FROM network_notices WHERE user_id=?',(owner,)).fetchone()[0]
    reset=after is not None and after>latest
    rows=[] if after is None or reset else c.execute('SELECT id,sequence FROM network_notices WHERE user_id=? AND sequence>? ORDER BY sequence LIMIT 100',(owner,after)).fetchall()
    return {'latestSequence':latest,'nextSequence':latest if after is None or reset else rows[-1]['sequence'] if rows else after,'reset':reset,
            'items':[dict(r)|{'kind':'network_quota'} for r in rows]}

def history(c,job):
    return [dict(r) for r in c.execute('SELECT id,period,quota_bytes AS quotaBytes,overage,created AS createdAt FROM network_notices WHERE job_id=? ORDER BY sequence DESC LIMIT 12',(job,))]
