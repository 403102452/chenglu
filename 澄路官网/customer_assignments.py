"""One operator workflow backed by the website's existing orders and devices."""
import json,time
import account_vault, client_authority, service_lifecycle
from operations import OpsError

def initialize(c):
    c.execute('''CREATE TABLE IF NOT EXISTS account_delivery_receipts(
      account_id TEXT NOT NULL REFERENCES account_inventory(id),
      device_id TEXT NOT NULL REFERENCES client_devices(id),
      version INTEGER NOT NULL,seen_at INTEGER NOT NULL,
      PRIMARY KEY(account_id,device_id))''')

def listing(c):
    stamp=int(time.time())
    users=[dict(r) for r in c.execute("SELECT id,email,created_at FROM users WHERE role='customer' ORDER BY created_at DESC")]
    licenses=[]
    for r in c.execute('SELECT l.*,o.status AS order_status,o.products AS products FROM client_licenses l JOIN orders o ON o.id=l.order_id ORDER BY l.created DESC'):
        item=client_authority.metadata(c,r)
        item.update(user_id=r['user_id'],order_status=r['order_status'])
        item['can_assign']=item['active'] and 'claude' in [p['id'] for p in json.loads(r['products'])] and not service_lifecycle.blocked(c,r['order_id'],'membership') and not c.execute('SELECT 1 FROM client_customer_status WHERE user_id=? AND banned!=0',(r['user_id'],)).fetchone()
        licenses.append(item)
    accounts=[]
    for r in c.execute('SELECT a.*,o.user_id FROM account_inventory a LEFT JOIN orders o ON o.id=a.order_id ORDER BY a.created_at DESC,a.id'):
        cred=account_vault.metadata(c,r['id'])
        seen=c.execute('''SELECT MAX(r.seen_at) FROM account_delivery_receipts r
          JOIN client_devices d ON d.id=r.device_id JOIN client_licenses l ON l.id=d.license_id
          WHERE r.account_id=? AND r.version=? AND d.revoked=0 AND l.order_id=?''',(r['id'],r['version'],r['order_id'])).fetchone()[0]
        accounts.append({k:r[k] for k in ('id','email','product_id','status','expires_at','order_id','user_id','version')} | {
            'can_assign':r['status']=='ready' and not r['order_id'] and bool(r['expires_at'] and r['expires_at']>stamp) and r['product_id']=='claude' and bool(cred and cred['customer_ready']),
            'login_ready':bool(cred and cred['customer_ready']),'received_at':seen})
    return {'customers':users,'licenses':licenses,'accounts':accounts}

def assign(c,admin,data,directory,h):
    if admin['role']!='admin':raise OpsError('需要管理员权限',403)
    client_authority.require_enabled()
    user=c.execute("SELECT * FROM users WHERE id=? AND role='customer'",(data.get('user_id'),)).fetchone()
    if not user:raise OpsError('客户不存在',404)
    if c.execute('SELECT 1 FROM client_customer_status WHERE user_id=? AND banned!=0',(user['id'],)).fetchone():raise OpsError('客户已停用',409)
    license=c.execute('SELECT * FROM client_licenses WHERE id=? AND user_id=?',(data.get('license_id'),user['id'])).fetchone()
    client_authority._live(c,license)
    if service_lifecycle.blocked(c,license['order_id'],'membership'):raise OpsError('账号权益正在退款或已停用',409)
    a=c.execute('SELECT * FROM account_inventory WHERE id=?',(data.get('account_id'),)).fetchone()
    if not a:raise OpsError('库存不存在',404)
    if a['status']=='assigned' and a['order_id']==license['order_id']:
        return {'ok':True,'duplicate':True,'account_id':a['id'],'user_id':user['id']}
    if type(data.get('version')) is not int or data['version']!=a['version']:raise OpsError('库存已变化，请刷新后重试',409)
    if a['status']!='ready' or a['order_id'] or not a['expires_at'] or a['expires_at']<=int(time.time()):raise OpsError('此账号不可分配，请选择未分配且有效的库存',409)
    if a['product_id']!='claude':raise OpsError('此平台尚未接入客户端账号列表',409)
    import json
    order=c.execute('SELECT * FROM orders WHERE id=?',(license['order_id'],)).fetchone()
    if a['product_id'] not in [p['id'] for p in json.loads(order['products'])]:raise OpsError('所选授权不包含此平台账号权益',409)
    if c.execute("SELECT 1 FROM account_inventory WHERE order_id=? AND product_id=? AND status='assigned'",(license['order_id'],a['product_id'])).fetchone():raise OpsError('此授权已有账号，请在账号供给中办理换号',409)
    cred=account_vault.metadata(c,a['id'])
    if not cred or not cred['customer_ready']:raise OpsError('请先准备此账号的客户端登录资料',409)
    c.execute("UPDATE account_inventory SET status='assigned',order_id=?,version=version+1 WHERE id=?",(license['order_id'],a['id']))
    note='管理员为客户 '+user['email']+' 分配账号；客户端按绑定授权接收。'
    c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(a['id'],'assign',note,int(time.time())))
    h.event(c,admin,license['order_id'],'account_assigned',note)
    h.event_audit(c,admin,'customer_account_assigned',a['id'])
    return {'ok':True,'account_id':a['id'],'user_id':user['id']}

def received(c,device,account):
    c.execute('''INSERT INTO account_delivery_receipts VALUES(?,?,?,?)
      ON CONFLICT(account_id,device_id) DO UPDATE SET version=excluded.version,seen_at=excluded.seen_at''',
      (account['id'],device['id'],account['version'],int(time.time())))
