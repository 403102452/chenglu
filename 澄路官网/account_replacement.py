"""Atomic inventory replacement; upstream revocation is operator-confirmed.

The caller holds BEGIN IMMEDIATE. No vendor calls, new charge, extra license,
or credential copies occur here. Old delivery rows remain customer-scoped.
"""
import hashlib,json,re
from operations import OpsError,txt,now,uid

def initialize(c):
    c.execute('''CREATE TABLE IF NOT EXISTS account_replacements(
      id TEXT PRIMARY KEY,request_key TEXT UNIQUE NOT NULL,request_hash TEXT NOT NULL,
      old_account_id TEXT UNIQUE NOT NULL REFERENCES account_inventory(id),
      new_account_id TEXT UNIQUE NOT NULL REFERENCES account_inventory(id),
      order_id TEXT NOT NULL REFERENCES orders(id),actor_id TEXT NOT NULL REFERENCES users(id),
      evidence TEXT NOT NULL,expires_at INTEGER NOT NULL,created_at INTEGER NOT NULL)''')

def public_result(r):
    return {k:r[k] for k in ('id','old_account_id','new_account_id','order_id','expires_at')}

def replace(c,user,data,directory,h):
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    if not c.in_transaction:raise RuntimeError('replacement requires a write transaction')
    key=txt(data,'request_key',80)
    if not re.fullmatch(r'[A-Za-z0-9_-]{8,80}',key):raise OpsError('换号请求编号格式不正确')
    old_id=txt(data,'old_account_id',40);new_id=txt(data,'new_account_id',40)
    evidence=txt(data,'evidence',2000)
    if old_id==new_id:raise OpsError('新旧账号不能相同')
    if data.get('upstream_revoked') is not True:raise OpsError('请先确认旧账号在上游的权限已实际回收')
    for k in ('old_version','new_version'):
        if type(data.get(k)) is not int or data[k]<1:raise OpsError('账号版本格式不正确')
    fingerprint=hashlib.sha256(json.dumps([old_id,new_id,data['old_version'],data['new_version'],evidence],ensure_ascii=False,separators=(',',':')).encode()).hexdigest()
    prior=c.execute('SELECT * FROM account_replacements WHERE request_key=?',(key,)).fetchone()
    if prior:
        if prior['request_hash']!=fingerprint:raise OpsError('重复请求的换号内容不同',409)
        return {'replacement':public_result(prior)}
    old=c.execute('SELECT * FROM account_inventory WHERE id=?',(old_id,)).fetchone()
    new=c.execute('SELECT * FROM account_inventory WHERE id=?',(new_id,)).fetchone()
    if not old or not new:raise OpsError('账号不存在',404)
    if old['version']!=data['old_version'] or new['version']!=data['new_version']:raise OpsError('库存已变化，请刷新后重新核对',409)
    if c.execute('SELECT 1 FROM account_replacements WHERE old_account_id=? OR new_account_id=?',(old_id,new_id)).fetchone():raise OpsError('该账号已完成换号，请刷新',409)
    stamp=now()
    if old['status'] not in ('assigned','disabled','revoked') or not old['order_id'] or not old['expires_at'] or old['expires_at']<=stamp:raise OpsError('原账号必须属于仍在有效期内的已分配订单',409)
    if new['status']!='ready' or new['order_id'] or new['product_id']!=old['product_id'] or not new['expires_at'] or new['expires_at']<old['expires_at']:raise OpsError('请选择同产品的未分配库存，且有效期须覆盖原账号剩余期限',409)
    if c.execute('SELECT 1 FROM account_renewals WHERE account_id=?',(new_id,)).fetchone():raise OpsError('新库存已有续费历史，不能重新分配',409)
    import service_lifecycle,account_vault
    order=c.execute('SELECT * FROM orders WHERE id=?',(old['order_id'],)).fetchone()
    owner=c.execute('SELECT * FROM users WHERE id=?',(order['user_id'],)).fetchone() if order else None
    if not owner or owner['role']!='customer' or c.execute('SELECT 1 FROM client_customer_status WHERE user_id=? AND banned!=0',(owner['id'],)).fetchone():raise OpsError('客户已封禁或不可用',403)
    if old['product_id'] not in [p['id'] for p in json.loads(order['products'])]:raise OpsError('原订单产品与账号不一致',409)
    active=c.execute("SELECT * FROM account_renewals WHERE account_id=? AND status='active' ORDER BY id",(old_id,)).fetchall()
    for order_id in [order['id']]+[r['order_id'] for r in active]:
        term=c.execute('SELECT * FROM orders WHERE id=?',(order_id,)).fetchone()
        if not term or term['user_id']!=owner['id'] or term['status'] not in service_lifecycle.PAID or service_lifecycle.blocked(c,order_id,'membership'):raise OpsError('原订单或续费权益已停用、退款中或不可用',409)
        if c.execute("SELECT 1 FROM upstream_tasks WHERE order_id=? AND kind='membership' AND state NOT IN ('completed','cancelled')",(order_id,)).fetchone():raise OpsError('存在未完成的账号撤权任务，请先核对',409)
    if c.execute("SELECT 1 FROM account_inventory WHERE order_id=? AND product_id=? AND id!=? AND status!='revoked'",(order['id'],old['product_id'],old_id)).fetchone():raise OpsError('订单有其他未回收的同类账号，请先核对',409)
    # Decryption and login configuration validation finish before any mutation.
    account_vault.check_deliverable(c,new_id,directory)
    ident=uid('R');record=dict(id=ident,request_key=key,request_hash=fingerprint,old_account_id=old_id,new_account_id=new_id,order_id=order['id'],actor_id=user['id'],evidence=evidence,expires_at=old['expires_at'],created_at=stamp)
    c.execute('INSERT INTO account_replacements(id,request_key,request_hash,old_account_id,new_account_id,order_id,actor_id,evidence,expires_at,created_at) VALUES(?,?,?,?,?,?,?,?,?,?)',tuple(record.values()))
    c.execute("UPDATE account_inventory SET status='revoked',version=version+1 WHERE id=?",(old_id,))
    c.execute("UPDATE account_inventory SET status='assigned',order_id=?,expires_at=?,version=version+1 WHERE id=?",(order['id'],old['expires_at'],new_id))
    c.execute("UPDATE account_renewals SET account_id=? WHERE account_id=? AND status='active'",(new_id,old_id))
    c.execute("UPDATE client_login_waits SET state='cancelled' WHERE account_id=? AND state='waiting'",(old_id,))
    # A previously revoked row retains its actual revocation date for 30-day history.
    if old['status']!='revoked':c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(old_id,'revoke','换号回收；记录 '+ident,stamp))
    for account_id,action in ((old_id,'replacement_out'),(new_id,'assign')):
        c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(account_id,action,'换号记录 '+ident,stamp))
    h.event(c,user,order['id'],'account_replaced','已更换账号，保留原订单及剩余期限；记录 '+ident)
    h.event_audit(c,user,'account_replaced',ident)
    return {'replacement':public_result(record)}
