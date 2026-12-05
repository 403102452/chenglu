"""账务、邮箱准备、账号库存；外部供应商结果与本地流程分开记录。"""
import datetime, hashlib, json, re, secrets, time

class OpsError(Exception):
    def __init__(self,message,code=400):self.message,self.code=message,code

def now():return int(time.time())
def uid(prefix):return prefix+secrets.token_hex(8)
def txt(d,k,n=2000,required=True):
    v=d.get(k,'')
    if not isinstance(v,str) or len(v)>n or (required and not v.strip()):raise OpsError('请检查 '+k+' 的格式或长度')
    return v.strip()
def amount(d):
    n=d.get('amount_cents')
    if type(n) is not int or not 0<n<=100000000:raise OpsError('金额必须为正整数分，且不超过 100 万元')
    return n

def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS wallet_ledger(id INTEGER PRIMARY KEY AUTOINCREMENT,user_id TEXT NOT NULL REFERENCES users(id),delta INTEGER NOT NULL,kind TEXT NOT NULL,reference TEXT NOT NULL,created_at INTEGER NOT NULL,UNIQUE(user_id,kind,reference));
    CREATE TABLE IF NOT EXISTS topups(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),amount_cents INTEGER NOT NULL,payment_reference TEXT NOT NULL,status TEXT NOT NULL,note TEXT NOT NULL DEFAULT '',request_key TEXT NOT NULL,created_at INTEGER NOT NULL,UNIQUE(user_id,request_key));
    CREATE TABLE IF NOT EXISTS withdrawals(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),amount_cents INTEGER NOT NULL,status TEXT NOT NULL,note TEXT NOT NULL DEFAULT '',created_at INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS money_receipts(reference TEXT PRIMARY KEY,kind TEXT NOT NULL,target TEXT NOT NULL,created_at INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS mailbox_batches(id TEXT PRIMARY KEY,domain TEXT NOT NULL,product_id TEXT NOT NULL REFERENCES products(id),created_at INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS account_inventory(id TEXT PRIMARY KEY,batch_id TEXT NOT NULL REFERENCES mailbox_batches(id),email TEXT UNIQUE NOT NULL,product_id TEXT NOT NULL REFERENCES products(id),status TEXT NOT NULL,provider_reference TEXT NOT NULL DEFAULT '',evidence TEXT NOT NULL DEFAULT '',expires_at INTEGER,order_id TEXT REFERENCES orders(id),created_at INTEGER NOT NULL,version INTEGER NOT NULL DEFAULT 1);
    CREATE TABLE IF NOT EXISTS inventory_events(id INTEGER PRIMARY KEY AUTOINCREMENT,account_id TEXT NOT NULL REFERENCES account_inventory(id),action TEXT NOT NULL,note TEXT NOT NULL,created_at INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS quote_history(id INTEGER PRIMARY KEY AUTOINCREMENT,order_id TEXT NOT NULL REFERENCES orders(id),version INTEGER NOT NULL,amount_cents INTEGER NOT NULL,plan TEXT NOT NULL,payment_info TEXT NOT NULL,created_at INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS account_renewals(id INTEGER PRIMARY KEY AUTOINCREMENT,account_id TEXT NOT NULL REFERENCES account_inventory(id),order_id TEXT NOT NULL REFERENCES orders(id),product_id TEXT NOT NULL,previous_expires_at INTEGER NOT NULL,expires_at INTEGER NOT NULL,status TEXT NOT NULL DEFAULT 'active',created_at INTEGER NOT NULL,UNIQUE(order_id,product_id));
    ''')
    c.execute("INSERT OR IGNORE INTO settings VALUES('paymentInstructions','')")
    import procurement
    procurement.initialize(c)
    import account_replacement
    account_replacement.initialize(c)

def balance(c,user_id):return c.execute('SELECT COALESCE(SUM(delta),0) FROM wallet_ledger WHERE user_id=?',(user_id,)).fetchone()[0]
def expiry_value(d):
    try:value=int(datetime.datetime.strptime(txt(d,'expires_on',10),'%Y-%m-%d').replace(tzinfo=datetime.timezone.utc).timestamp())+86399
    except ValueError:raise OpsError('有效期格式为 YYYY-MM-DD')
    if value<=now():raise OpsError('有效期不能早于当前时间')
    return value

def account_rows(c,user=None):
    rows=[dict(r) for r in c.execute('SELECT a.* FROM account_inventory a'+(' JOIN orders o ON o.id=a.order_id WHERE o.user_id=?' if user else '')+' ORDER BY a.created_at DESC,a.id',(user['id'],) if user else ())]
    for a in rows:
        replacement=c.execute('SELECT old_account_id,new_account_id,created_at FROM account_replacements WHERE old_account_id=?',(a['id'],)).fetchone()
        a['replacement']=dict(replacement) if replacement else None
        import account_vault
        a['credentials']=account_vault.metadata(c,a['id'])
        if not user:
            health=c.execute('SELECT outcome,note,checked_at FROM account_health WHERE account_id=?',(a['id'],)).fetchone()
            a['health']=dict(health) if health else None
            job=c.execute('SELECT id,status,created_at FROM registration_jobs WHERE account_id=? ORDER BY created_at DESC,rowid DESC LIMIT 1',(a['id'],)).fetchone()
            event=c.execute("SELECT action,note,created_at FROM inventory_events WHERE account_id=? AND action IN ('registration_registered','registration_needs_action','registration_failed') ORDER BY id DESC LIMIT 1",(a['id'],)).fetchone()
            a['registration']={'job_id':job['id'] if job else '', 'outcome':('exported' if job and job['status']=='exported' else event['action'].removeprefix('registration_') if event else ''),'note':event['note'] if event else '', 'reported_at':event['created_at'] if event else None}
        if user:
            a['can_launch']=False
            if a['credentials'] and a['credentials'].get('customer_ready'):
                import pickup
                try:pickup.entitled(c,user,a['id']);a['can_launch']=True
                except OpsError:pass
            for key in ('evidence','provider_reference','batch_id','registration_ip','registered_at'):a.pop(key,None)
        a['renewals']=[dict(r) for r in c.execute('SELECT order_id,previous_expires_at,expires_at,status,created_at FROM account_renewals WHERE account_id=? ORDER BY id',(a['id'],))]
    return rows

ACCOUNT_PRODUCTS={'claude','gpt','antigravity','muse'}

def delivery_readiness(c,order):
    """Current inventory evidence for every account product in this order."""
    items=[]
    for product in json.loads(order['products']):
        if product['id'] not in ACCOUNT_PRODUCTS:continue
        rows=c.execute('''SELECT a.*,v.customer_ready,v.client_login,v.email_login,o.status AS source_order_status FROM account_inventory a
          JOIN orders o ON o.id=a.order_id LEFT JOIN account_credentials v ON v.account_id=a.id
          WHERE a.product_id=? AND o.user_id=? AND (a.order_id=? OR EXISTS(
            SELECT 1 FROM account_renewals r WHERE r.account_id=a.id AND r.order_id=? AND r.product_id=a.product_id AND r.status='active'))''',
          (product['id'],order['user_id'],order['id'],order['id'])).fetchall()
        def reason(a):
            if a['status']!='assigned':return '账号已停用或未处于已分配状态'
            if a['source_order_status'] not in ('paid','delivering','delivered','completed'):return '关联账号原订单不支持交付'
            if not a['expires_at'] or a['expires_at']<=now():return '账号权益已到期或未记录有效期'
            import account_login
            try:account_login.require_configuration(a,a)
            except OpsError as error:return error.message
            return ''
        ready=next((a for a in rows if not reason(a)),None)
        items.append({'product_id':product['id'],'name':product['name'],'ready':ready is not None,
                      'account_id':ready['id'] if ready else None,
                      'reason':'' if ready else reason(rows[0]) if rows else ('待登记实际续期或分配新账号' if order['renewal_of'] else '待分配已验收账号')})
    return {'ready':all(i['ready'] for i in items),'items':items}

def delivery_check(c,order,directory):
    import client_authority
    client_authority.delivery_check(c,order,directory)
    import service_lifecycle
    if any(r['state']!='active' for r in service_lifecycle.components(c,order['id'])):raise OpsError('订单存在退款权益，请先核对交付方案',409)
    state=delivery_readiness(c,order)
    missing=[i['name']+'：'+i['reason'] for i in state['items'] if not i['ready']]
    if missing:raise OpsError('账号交付未就绪；'+'；'.join(missing),409)
    import account_vault
    for item in state['items']:account_vault.check_deliverable(c,item['account_id'],directory)

def refund_check(c,order_id):
    if c.execute("SELECT 1 FROM account_renewals r JOIN account_inventory a ON a.id=r.account_id WHERE r.status='active' AND (r.order_id=? OR a.order_id=?)",(order_id,order_id)).fetchone():raise OpsError('请先回收并记录相关续费权益；原订单退款前需先处理仍有效的续费订单',409)
def ledger(c,user_id,delta,kind,reference):
    if delta<0 and balance(c,user_id)<-delta:raise OpsError('余额不足')
    c.execute('INSERT INTO wallet_ledger(user_id,delta,kind,reference,created_at) VALUES(?,?,?,?,?)',(user_id,delta,kind,reference,now()))
def receipt(c,reference,kind,target):
    key=reference.strip().upper()
    if c.execute('SELECT 1 FROM money_receipts WHERE reference=?',(key,)).fetchone():raise OpsError('该收款流水已入账，请核对是否重复',409)
    c.execute('INSERT INTO money_receipts VALUES(?,?,?,?)',(key,kind,target,now()))
def payment_instructions(c):
    value=c.execute("SELECT value FROM settings WHERE key='paymentInstructions'").fetchone()[0]
    if value:return value
    import integration_config
    manual=integration_config.load().get('manual_payment',{})
    if manual.get('payee_name') and any(manual.get(name+'_qr_file') for name in ('wechat','alipay')):return '请按上方商家收款码付款，收款方：'+manual['payee_name']+'。核对收款人后付款，并提交支付参考号等待核实。'
    return ''
def wallet(c,user):
    return {'balance_cents':balance(c,user['id']),'ledger':[dict(r) for r in c.execute('SELECT * FROM wallet_ledger WHERE user_id=? ORDER BY id DESC LIMIT 200',(user['id'],))],'topups':[dict(r) for r in c.execute('SELECT * FROM topups WHERE user_id=? ORDER BY created_at DESC',(user['id'],))],'withdrawals':[dict(r) for r in c.execute('SELECT * FROM withdrawals WHERE user_id=? ORDER BY created_at DESC',(user['id'],))],'payment_instructions':payment_instructions(c)}

def attention(c,user,admin=False):
    """Derive current work from durable records; never imply a live supplier health check."""
    timestamp=now();items=[]
    def add(kind,row,title,detail,view,priority=1):
        items.append({'key':kind+':'+row['id'],'kind':kind,'target':row['id'],
                      'title':title,'detail':detail,'view':view,'priority':priority})
    args=() if admin else (user['id'],)
    for r in c.execute('SELECT * FROM orders'+('' if admin else ' WHERE user_id=?'),args):
        state=r['status'];expired=state in ('quoted','awaiting_payment') and r['quote_expires'] and r['quote_expires']<=timestamp
        titles=({'pending_review':'待制定方案','payment_review':'待核实订单付款','paid':'待安排交付','delivering':'待完成交付','refund_requested':'待处理订单退款'} if admin else {'quoted':'待确认方案','awaiting_payment':'待付款','delivered':'待验收交付','refund_requested':'退款审核中'})
        if expired:add('quote_expired',r,'方案已过期','请更新方案后再确认付款。' if admin else '请通过订单工单联系商家更新方案。','orders')
        elif state in titles:add('order_'+state,r,titles[state],r['id'],'orders',0 if state=='refund_requested' else 1)
    for table,label in (('topups','充值'),('withdrawals','余额退款')):
        for r in c.execute('SELECT * FROM '+table+" WHERE status='pending'"+('' if admin else ' AND user_id=?'),args):
            add(table,r,('待核实' if admin else '处理中：')+label,r['id'],'finance' if admin else 'wallet')
    for r in c.execute("SELECT * FROM tickets WHERE status!='closed'"+('' if admin else ' AND user_id=?'),args):
        if admin or r['status']=='replied':add('ticket',r,'工单待跟进' if admin else '工单已有回复',r['subject'],'tickets')
    query='SELECT a.* FROM account_inventory a'+('' if admin else ' JOIN orders o ON o.id=a.order_id WHERE o.user_id=?')
    for r in c.execute(query,args):
        state=r['status'];view='supply' if admin else 'my-accounts'
        if state in ('registered_pending_subscription','ready','assigned') and (admin or state=='assigned'):
            import account_vault
            record=account_vault.metadata(c,r['id'])
            if not record or not record['customer_ready']:
                add('account_credentials_pending',r,'待准备客户端一键登录' if admin else '商家正在准备账号登录',r['email'],view,2)
        if state in ('failed','disabled'):
            add('account_issue',r,'账号需要处理' if admin else '账号异常，请联系售后',r['email'],view,0)
        elif state in ('ready','assigned') and r['expires_at']:
            remaining=r['expires_at']-timestamp
            if remaining<=0:add('account_expired',r,'账号订阅已到期',r['email'],view,0)
            elif remaining<=7*86400:add('account_expiring',r,'账号订阅将在 7 天内到期',r['email'],view)
        elif admin and state in ('mailbox_pending','platform_pending','registered_pending_subscription'):
            add('account_pending',r,{'mailbox_pending':'待创建邮箱','platform_pending':'待注册平台账号','registered_pending_subscription':'已注册，待人工充值会员'}[state],r['email'],view,2)
    items.sort(key=lambda item:(item['priority'],item['kind'],item['target']))
    return {'attention':items,'checked_at':timestamp,'urgent_count':sum(i['priority']==0 for i in items)}

def get(c,user,path):
    if path=='/api/admin/procurement':
        import procurement
        return procurement.listing(c,user)
    page=re.fullmatch('/api/admin/procurement/history/([0-9]{1,19})',path)
    if page:
        import procurement
        return procurement.listing(c,user,int(page.group(1)))
    if path in ('/api/ops/attention','/api/admin/ops/attention'):
        admin=path.startswith('/api/admin/')
        if admin and user['role']!='admin':raise OpsError('需要管理员权限',403)
        return attention(c,user,admin)
    if path=='/api/ops/wallet':return wallet(c,user)
    if path=='/api/ops/accounts':return {'accounts':account_rows(c,user)}
    if path=='/api/admin/ops':
        return {'accounts':account_rows(c),'batches':[dict(r) for r in c.execute('SELECT * FROM mailbox_batches ORDER BY created_at DESC')],'topups':[dict(r) for r in c.execute('SELECT t.*,u.email FROM topups t JOIN users u ON u.id=t.user_id ORDER BY created_at DESC')],'withdrawals':[dict(r) for r in c.execute('SELECT w.*,u.email FROM withdrawals w JOIN users u ON u.id=w.user_id ORDER BY created_at DESC')],'balances':[dict(r) for r in c.execute('SELECT u.email,u.id,COALESCE(SUM(l.delta),0) balance_cents FROM users u LEFT JOIN wallet_ledger l ON u.id=l.user_id GROUP BY u.id')],'inventory_events':[dict(r) for r in c.execute('SELECT e.*,a.email FROM inventory_events e JOIN account_inventory a ON a.id=e.account_id ORDER BY e.id DESC LIMIT 100')]}
    return None

def post(c,user,path,d,h):
    if path in ('/api/admin/procurement','/api/admin/procurement/void'):
        import procurement
        return procurement.void(c,user,d,h) if path.endswith('/void') else procurement.record(c,user,d,h)
    if path=='/api/ops/topups':
        h.limit(c,'topups:'+user['id'],20,3600)
        if not payment_instructions(c):raise OpsError('商家尚未配置收款说明，请先通过工单咨询')
        n=amount(d);reference=txt(d,'payment_reference',300);key=txt(d,'request_key',80)
        old=c.execute('SELECT * FROM topups WHERE user_id=? AND request_key=?',(user['id'],key)).fetchone()
        if old:
            if old['amount_cents']!=n or old['payment_reference']!=reference:raise OpsError('重复请求的内容不同',409)
            return {'id':old['id']}
        ident=uid('RC');c.execute('INSERT INTO topups(id,user_id,amount_cents,payment_reference,status,request_key,created_at) VALUES(?,?,?,?,?,?,?)',(ident,user['id'],n,reference,'pending',key,now()));h.event_audit(c,user,'topup_requested',ident);return {'id':ident}
    if path=='/api/ops/withdrawals':
        n=amount(d)
        if c.execute("SELECT 1 FROM withdrawals WHERE user_id=? AND status='pending'",(user['id'],)).fetchone():raise OpsError('已有余额退款申请处理中',409)
        ident=uid('WD');ledger(c,user['id'],-n,'withdrawal_hold',ident)
        c.execute('INSERT INTO withdrawals VALUES(?,?,?,?,?,?)',(ident,user['id'],n,'pending',txt(d,'note',1000),now()));h.event_audit(c,user,'withdrawal_requested',ident);return {'id':ident}
    if path=='/api/admin/ops/topup':
        ident=txt(d,'id',40);r=c.execute('SELECT * FROM topups WHERE id=?',(ident,)).fetchone()
        if not r:raise OpsError('充值单不存在',404)
        if r['status']!='pending':raise OpsError('充值单已处理',409)
        action=txt(d,'action',20);note=txt(d,'note',1000)
        if action=='approve':
            reference=txt(d,'receipt',300);receipt(c,reference,'topup',ident);ledger(c,r['user_id'],r['amount_cents'],'topup',ident);state='credited'
        elif action=='reject':state='rejected'
        else:raise OpsError('不支持的操作')
        c.execute('UPDATE topups SET status=?,note=? WHERE id=?',(state,note,ident));h.event_audit(c,user,'topup_'+action,ident);return {'ok':True}
    if path=='/api/admin/ops/withdrawal':
        ident=txt(d,'id',40);r=c.execute('SELECT * FROM withdrawals WHERE id=?',(ident,)).fetchone()
        if not r:raise OpsError('退款申请不存在',404)
        if r['status']!='pending':raise OpsError('退款申请已处理',409)
        action=txt(d,'action',20);note=txt(d,'note',1000)
        if action=='complete':receipt(c,txt(d,'receipt',300),'withdrawal',ident);state='refunded'
        elif action=='reject':ledger(c,r['user_id'],r['amount_cents'],'withdrawal_release',ident);state='rejected'
        else:raise OpsError('不支持的操作')
        c.execute('UPDATE withdrawals SET status=?,note=? WHERE id=?',(state,note,ident));h.event_audit(c,user,'withdrawal_'+action,ident);return {'ok':True}
    if path=='/api/admin/ops/batches':
        domain=txt(d,'domain',253).lower();prefix=txt(d,'prefix',25);product=txt(d,'product_id',30);count=d.get('count')
        if not re.fullmatch(r'(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}',domain):raise OpsError('请输入有效域名，不要包含网址前缀')
        if not re.fullmatch('[a-z][a-z0-9-]{0,24}',prefix):raise OpsError('邮箱前缀使用小写字母、数字或短横线，且以字母开头')
        if type(count) is not int or not 1<=count<=100:raise OpsError('每批支持 1 至 100 个')
        if not c.execute('SELECT 1 FROM products WHERE id=?',(product,)).fetchone():raise OpsError('产品不存在')
        key=txt(d,'request_key',80);ident='B'+hashlib.sha256((user['id']+key).encode()).hexdigest()[:20]
        old=c.execute('SELECT * FROM mailbox_batches WHERE id=?',(ident,)).fetchone()
        if old:
            prior=[dict(a) for a in c.execute('SELECT email FROM account_inventory WHERE batch_id=?',(ident,))]
            if old['domain']!=domain or old['product_id']!=product or len(prior)!=count or any(not a['email'].startswith(prefix+'-') for a in prior):raise OpsError('批次请求内容不同',409)
            return {'id':ident}
        c.execute('INSERT INTO mailbox_batches VALUES(?,?,?,?)',(ident,domain,product,now()))
        for i in range(count):
            email=f'{prefix}-{secrets.token_hex(4)}@{domain}'
            c.execute('INSERT INTO account_inventory(id,batch_id,email,product_id,status,created_at) VALUES(?,?,?,?,?,?)',(uid('A'),ident,email,product,'mailbox_pending',now()))
        h.event_audit(c,user,'mailbox_batch_planned',ident);return {'id':ident,'count':count,'note':'仅生成待创建清单，尚未创建邮箱或平台账号'}
    if path=='/api/admin/ops/account':
        ident=txt(d,'id',40);r=c.execute('SELECT * FROM account_inventory WHERE id=?',(ident,)).fetchone()
        if not r:raise OpsError('账号记录不存在',404)
        if type(d.get('version')) is not int or d['version']!=r['version']:raise OpsError('账号记录已更新，请刷新',409)
        action=txt(d,'action',30);state=r['status'];fields={};note=txt(d,'evidence',2000)
        if action=='mailbox_ready':
            if state not in ('mailbox_pending','failed'):raise OpsError('当前状态不能确认邮箱',409)
            fields.update(status='platform_pending',provider_reference=txt(d,'provider_reference',200))
        elif action=='platform_ready':
            if state not in ('platform_pending','registered_pending_subscription'):raise OpsError('必须先完成邮箱与平台注册',409)
            fields.update(status='ready',expires_at=expiry_value(d))
        elif action=='renew':
            if state!='assigned':raise OpsError('仅已分配且未停用的账号可以续期',409)
            order=txt(d,'order_id',50);o=c.execute('SELECT * FROM orders WHERE id=?',(order,)).fetchone()
            original=c.execute('SELECT * FROM orders WHERE id=?',(r['order_id'],)).fetchone()
            if not o or o['status'] not in ('paid','delivering') or not o['renewal_of']:raise OpsError('请选择已收款的续费订单',409)
            if not original or original['user_id']!=o['user_id'] or original['status'] not in ('delivered','completed'):raise OpsError('账号归属不匹配，或原订单正在退款',409)
            source=c.execute('SELECT * FROM orders WHERE id=?',(o['renewal_of'],)).fetchone()
            if not source or source['status'] not in ('delivered','completed'):raise OpsError('续费来源订单当前不可续期',409)
            if o['renewal_of']!=r['order_id'] and not c.execute("SELECT 1 FROM account_renewals WHERE account_id=? AND order_id=? AND status='active'",(ident,o['renewal_of'])).fetchone():raise OpsError('续费订单与该账号没有关联',409)
            if r['product_id'] not in [p['id'] for p in json.loads(o['products'])]:raise OpsError('续费产品与账号不匹配')
            if c.execute('SELECT 1 FROM account_renewals WHERE order_id=? AND product_id=? UNION ALL SELECT 1 FROM account_inventory WHERE order_id=? AND product_id=?',(order,r['product_id'],order,r['product_id'])).fetchone():raise OpsError('该订单已处理过此产品，不可重复开通',409)
            expires=expiry_value(d)
            if expires<=r['expires_at']:raise OpsError('续期后的有效期必须晚于当前有效期')
            c.execute('INSERT INTO account_renewals(account_id,order_id,product_id,previous_expires_at,expires_at,created_at) VALUES(?,?,?,?,?,?)',(ident,order,r['product_id'],r['expires_at'],expires,now()))
            fields['expires_at']=expires
            h.event(c,user,order,'account_renewed','原账号续期已登记，等待交付验收')
        elif action=='reverse_renewal':
            order=txt(d,'order_id',50)
            term=c.execute("SELECT * FROM account_renewals WHERE account_id=? AND order_id=? AND status='active'",(ident,order)).fetchone()
            o=c.execute('SELECT * FROM orders WHERE id=?',(order,)).fetchone()
            member_refund=c.execute("SELECT 1 FROM component_refunds WHERE order_id=? AND kind='membership' AND state='requested'",(order,)).fetchone()
            if not term or not o or (o['status']!='refund_requested' and not member_refund):raise OpsError('仅整单或会员分项退款审核中的有效续费记录可回收',409)
            if c.execute("SELECT 1 FROM account_renewals WHERE account_id=? AND status='active' AND id>?",(ident,term['id'])).fetchone():raise OpsError('请先处理更晚的续费权益，避免覆盖后续有效期',409)
            c.execute("UPDATE account_renewals SET status='reversed' WHERE id=?",(term['id'],))
            fields['expires_at']=term['previous_expires_at']
            h.event(c,user,order,'renewal_reversed','本次续费权益已回收，账号期限恢复至续费前')
        elif action=='assign':
            if state!='ready' or not r['expires_at'] or r['expires_at']<=now():raise OpsError('只有未过期的可用账号可以分配',409)
            order=txt(d,'order_id',50);o=c.execute('SELECT * FROM orders WHERE id=?',(order,)).fetchone()
            if not o or o['status'] not in ('paid','delivering'):raise OpsError('订单必须已收款且尚未交付',409)
            if r['product_id'] not in [p['id'] for p in json.loads(o['products'])]:raise OpsError('账号产品与订单不匹配')
            if c.execute('SELECT 1 FROM account_inventory WHERE order_id=? AND product_id=? UNION ALL SELECT 1 FROM account_renewals WHERE order_id=? AND product_id=?',(order,r['product_id'],order,r['product_id'])).fetchone():raise OpsError('此订单已有同类账号或续费记录，请先处理旧分配',409)
            fields.update(status='assigned',order_id=order)
            h.event(c,user,order,'account_assigned','已分配对应产品的账号，等待完成交付')
        elif action=='revoke':
            if state not in ('assigned','disabled') or not r['order_id']:raise OpsError('仅已分配账号可记录权限回收',409)
            fields['status']='revoked'
        elif action=='disable':
            if state in ('disabled','revoked'):raise OpsError('当前状态不能停用',409)
            fields['status']='disabled'
        elif action=='failed':
            if state not in ('mailbox_pending','platform_pending','registered_pending_subscription'):raise OpsError('当前状态不能标记开通失败',409)
            fields['status']='failed'
        else:raise OpsError('不支持的操作')
        fields.update(evidence=note,version=r['version']+1)
        c.execute('UPDATE account_inventory SET '+','.join(k+'=?' for k in fields)+' WHERE id=?',(*fields.values(),ident))
        c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(ident,action,note,now()));h.event_audit(c,user,'inventory_'+action,ident);return {'ok':True}
    return None
