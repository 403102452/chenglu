"""Order component accounting and auditable manual upstream work; never calls a vendor."""
import hashlib,json,time,uuid
from operations import OpsError,ledger,receipt,txt
PAID=('paid','delivering','delivered','completed')
KINDS={'software':'软件','network':'网络','membership':'会员'}

def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS order_components(
      order_id TEXT NOT NULL REFERENCES orders(id),kind TEXT NOT NULL,
      amount_cents INTEGER NOT NULL CHECK(amount_cents>=0),days INTEGER,
      starts INTEGER,expires INTEGER,state TEXT NOT NULL DEFAULT 'active',
      PRIMARY KEY(order_id,kind));
    CREATE TABLE IF NOT EXISTS component_refunds(
      id TEXT PRIMARY KEY,order_id TEXT NOT NULL REFERENCES orders(id),kind TEXT NOT NULL,
      state TEXT NOT NULL,reason TEXT NOT NULL,amount_cents INTEGER NOT NULL DEFAULT 0,
      reference TEXT NOT NULL DEFAULT '',created INTEGER NOT NULL,updated INTEGER NOT NULL);
    CREATE UNIQUE INDEX IF NOT EXISTS component_refund_open ON component_refunds(order_id,kind) WHERE state!='rejected';
    CREATE TABLE IF NOT EXISTS upstream_tasks(
      id TEXT PRIMARY KEY,dedupe TEXT UNIQUE NOT NULL,order_id TEXT NOT NULL REFERENCES orders(id),
      license_id TEXT,kind TEXT NOT NULL,reason TEXT NOT NULL,resources TEXT NOT NULL,
      state TEXT NOT NULL DEFAULT 'pending',attempts INTEGER NOT NULL DEFAULT 0,
      receipt TEXT NOT NULL DEFAULT '',note TEXT NOT NULL DEFAULT '',
      version INTEGER NOT NULL DEFAULT 1,created INTEGER NOT NULL,updated INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS upstream_task_events(
      id INTEGER PRIMARY KEY AUTOINCREMENT,task_id TEXT NOT NULL REFERENCES upstream_tasks(id),
      actor_id TEXT REFERENCES users(id),state TEXT NOT NULL,note TEXT NOT NULL,created INTEGER NOT NULL);
    ''')
    import claude_refunds
    claude_refunds.initialize(c)

def components(c,order_id):
    return [dict(r) for r in c.execute('SELECT * FROM order_components WHERE order_id=? ORDER BY kind',(order_id,))]

def detail(c,order_id):
    return {'components':components(c,order_id),'component_refunds':[dict(r) for r in c.execute('SELECT * FROM component_refunds WHERE order_id=? ORDER BY created',(order_id,))],
            'refunded_cents':c.execute("SELECT COALESCE(SUM(amount_cents),0) FROM component_refunds WHERE order_id=? AND state='completed'",(order_id,)).fetchone()[0]}

def expected(order):
    ps=json.loads(order['products']);sku=ps[0].get('sku','') if len(ps)==1 else ''
    if sku=='software-lifetime':return {'software'},None
    if sku in ('bundle-pro','bundle-max'):return set(KINDS),30
    if sku in ('renew-pro-month','renew-pro-quarter','renew-max-month','renew-max-quarter'):return {'network','membership'},90 if sku.endswith('quarter') else 30
    raise OpsError('当前仅软件、全套及对应续费套餐支持分项权益',409)

def allocate(c,order,data):
    if order['status'] not in ('pending_review','quoted','awaiting_payment'):raise OpsError('仅付款前可调整分项；历史已付款订单不能补造价格',409)
    kinds,days=expected(order);values=data.get('components')
    if not isinstance(values,dict) or set(values)!=kinds:raise OpsError('请完整填写该套餐的软件、网络、会员分项')
    if any(type(v) is not int or v<0 for v in values.values()) or sum(values.values())!=order['amount_cents']:raise OpsError('分项金额须为非负整数分，合计必须等于订单金额')
    if data.get('confirmed') is not True:raise OpsError('请确认分项价格将供客户确认')
    c.execute('DELETE FROM order_components WHERE order_id=?',(order['id'],))
    c.executemany('INSERT INTO order_components(order_id,kind,amount_cents,days) VALUES(?,?,?,?)',[(order['id'],k,v,None if k=='software' else days) for k,v in values.items()])
    # A changed quote requires customer acceptance again, even if the total did not change.
    if order['status']=='awaiting_payment':c.execute("UPDATE orders SET status='quoted' WHERE id=?",(order['id'],))

def payment_check(c,order):
    import os
    try:kinds,_=expected(order)
    except OpsError:return
    rows=components(c,order['id'])
    if not rows and os.environ.get('CHENGLU_PRODUCTION')!='1':return
    if {r['kind'] for r in rows}!=kinds or sum(r['amount_cents'] for r in rows)!=order['amount_cents']:raise OpsError('付款前请先由商家确认分项权益金额，并重新确认方案',409)

def start(c,order_id,stamp):
    c.execute('UPDATE order_components SET starts=?,expires=CASE WHEN days IS NULL THEN NULL ELSE ?+days*86400 END WHERE order_id=? AND starts IS NULL',(stamp,stamp,order_id))

def blocked(c,order_id,kind):
    r=c.execute('SELECT state FROM order_components WHERE order_id=? AND kind=?',(order_id,kind)).fetchone()
    return bool(r and r['state']!='active')

def network_end(c,root,stamp=None):
    """None denotes a legacy order. 0 means split order without current network service."""
    if not components(c,root):return None
    stamp=int(time.time()) if stamp is None else stamp
    rows=c.execute("SELECT x.* FROM order_components x JOIN orders o ON o.id=x.order_id WHERE (o.id=? OR o.renewal_of=?) AND x.kind='network' AND x.state='active' AND o.status IN ('paid','delivering','delivered','completed') ORDER BY x.starts",(root,root)).fetchall()
    end=stamp
    for r in rows:
        if r['starts'] is not None and r['starts']<=end and r['expires']>end:end=r['expires']
    return end if end>stamp else 0

def enqueue(c,order_id,license_id,kind,reason,resources,dedupe):
    if not resources:return None
    existing=c.execute('SELECT id FROM upstream_tasks WHERE dedupe=?',(dedupe,)).fetchone()
    if existing:return existing['id']
    ident=str(uuid.uuid4());stamp=int(time.time())
    c.execute('INSERT INTO upstream_tasks(id,dedupe,order_id,license_id,kind,reason,resources,created,updated) VALUES(?,?,?,?,?,?,?,?,?)',(ident,dedupe,order_id,license_id,kind,reason,json.dumps(resources,ensure_ascii=False),stamp,stamp))
    c.execute('INSERT INTO upstream_task_events(task_id,state,note,created) VALUES(?,?,?,?)',(ident,'pending',reason,stamp))
    return ident

def credential_keys(proxy):
    """Opaque account identities, independent of labels and endpoint aliases.

    Conservatively quarantine the same authentication material even if an admin
    changes its protocol/hostname/port. This cannot prove upstream revocability.
    """
    kind=proxy.get('type')
    if kind in ('http','socks5'):
        identities=[['basic',proxy.get('username'),proxy.get('password')],
                    ['principal',proxy.get('server','').lower().rstrip('.'),proxy.get('port'),proxy.get('username')]]
    elif kind in ('vmess','vless'):
        identities=[['uuid',str(proxy.get('uuid','')).lower()]]
    else:identities=[['password',proxy.get('password')]]
    return {hashlib.sha256(('chenglu-network-identity-v1:'+json.dumps(x,separators=(',',':'))).encode()).hexdigest() for x in identities}

def exit_resources(exits):
    # Keep the legacy aggregate fingerprint for old task evidence/deduplication.
    result=[]
    for e in exits:
        proxies=e['provider']['proxies']
        legacy=sorted([{k:v for k,v in p.items() if k not in ('name','udp','tls','sni','servername','network','flow','client-fingerprint')} for p in proxies],key=lambda p:json.dumps(p,sort_keys=True))
        result.append({'id':e['id'],'ip':e['expectedIPv4'],
                       'fingerprint':hashlib.sha256(json.dumps(legacy,sort_keys=True,separators=(',',':')).encode()).hexdigest(),
                       'identityVersion':1,'credentials':sorted(set().union(*(credential_keys(p) for p in proxies)))})
    return result

def resources_overlap(left,right):
    for a in left:
        for b in right:
            if a.get('fingerprint') and a.get('fingerprint')==b.get('fingerprint'):return True
            if a.get('identityVersion')==1 and b.get('identityVersion')==1:
                if set(a.get('credentials',[])) & set(b.get('credentials',[])):return True
            elif a.get('ip') and a.get('ip')==b.get('ip'):
                # Old task records cannot establish independent credentials.
                # Do not infer a safe shared assignment from an aggregate hash.
                return True
    return False

def queue_network(c,license,values,reason,key):
    return enqueue(c,license['order_id'],license['id'],'network',reason,exit_resources(values.get('exits',[])),key)

def check_new_exits(c,exits):
    resources=exit_resources(exits)
    for task in c.execute("SELECT resources FROM upstream_tasks WHERE kind='network' AND state!='cancelled'"):
        if resources_overlap(resources,json.loads(task['resources'])):raise OpsError('线路凭据已进入撤权流程，或旧记录尚不能确认凭据隔离；请核验上游并使用独立新凭据',409)

def pending_network(c,license_id):
    return bool(c.execute("SELECT 1 FROM upstream_tasks WHERE license_id=? AND kind='network' AND state NOT IN ('completed','cancelled')",(license_id,)).fetchone())

def ensure_refund_tasks(c,order,kind,directory,reason,key):
    if kind in ('software','network','all'):
        import client_authority
        root=order['renewal_of'] or order['id']
        license=c.execute('SELECT * FROM client_licenses WHERE order_id=?',(root,)).fetchone()
        if license:enqueue(c,order['id'],license['id'],'network',reason,exit_resources(client_authority._open(directory,license['id'],license['secret']).get('exits',[])),key+':network')
    if kind in ('membership','all') and components(c,order['id']):
        resources=[{'account_id':r['id']} for r in c.execute('SELECT id FROM account_inventory WHERE order_id=?',(order['id'],))]
        resources += [{'renewal_order':order['id'],'account_id':r['account_id']} for r in c.execute("SELECT account_id FROM account_renewals WHERE order_id=? AND status='active'",(order['id'],))]
        enqueue(c,order['id'],None,'membership',reason,resources,key+':membership')

def open_refund(c,order,user,data,directory):
    kind=data.get('kind');row=c.execute('SELECT * FROM order_components WHERE order_id=? AND kind=?',(order['id'],kind)).fetchone()
    if not row or row['state']!='active' or order['status'] not in PAID:raise OpsError('此分项当前不能申请退款',409)
    # Do not revoke a shared account or exit underneath a different paid extension.
    if not order['renewal_of'] and kind in ('software','network','membership') and c.execute("SELECT 1 FROM orders WHERE renewal_of=? AND status IN ('paid','delivering','delivered','completed','refund_requested')",(order['id'],)).fetchone():raise OpsError('原套餐还有续费权益，请先处理关联续费订单再退原套餐',409)
    reason=txt(data,'reason',2000);ident=str(uuid.uuid4());stamp=int(time.time())
    c.execute("INSERT INTO component_refunds(id,order_id,kind,state,reason,created,updated) VALUES(?,?,?,'requested',?,?,?)",(ident,order['id'],kind,reason,stamp,stamp))
    c.execute("UPDATE order_components SET state='refund_requested' WHERE order_id=? AND kind=?",(order['id'],kind))
    ensure_refund_tasks(c,order,kind,directory,'分项退款：'+KINDS[kind],ident)
    return ident

def finish_refund(c,order,data):
    refund=c.execute("SELECT * FROM component_refunds WHERE id=? AND order_id=? AND state='requested'",(data.get('refund_id'),order['id'])).fetchone()
    if not refund:raise OpsError('退款申请已变化，请刷新',409)
    if order['status'] not in PAID:raise OpsError('订单状态已变化，不能重复退款',409)
    component=c.execute('SELECT * FROM order_components WHERE order_id=? AND kind=?',(order['id'],refund['kind'])).fetchone()
    if data.get('confirmed') is not True:raise OpsError('请核对实际退款金额及到账凭据')
    amount=data.get('amount_cents')
    if type(amount) is not int or not 0<=amount<=component['amount_cents']:raise OpsError('退款金额不得超过该分项成交金额')
    import claude_refunds
    claim=claude_refunds.pending(c,order['id'],refund['id'])
    quoted=claude_refunds.approved_amount(claim,data)
    if quoted is not None and amount!=quoted:raise OpsError('封号退款必须使用已锁定的事发时剩余期限金额',409)
    if c.execute("SELECT 1 FROM upstream_tasks WHERE dedupe LIKE ? AND state NOT IN ('completed','cancelled')",(refund['id']+':%',)).fetchone():raise OpsError('请先完成对应上游撤权任务并记录实际回执',409)
    if refund['kind']=='membership':
        if c.execute("SELECT 1 FROM account_inventory WHERE order_id=? AND status!='revoked'",(order['id'],)).fetchone() or c.execute("SELECT 1 FROM account_renewals WHERE order_id=? AND status='active'",(order['id'],)).fetchone():raise OpsError('请先回收对应账号或续费权益',409)
    reference=txt(data,'reference',1000)
    if c.execute("SELECT 1 FROM wallet_ledger WHERE kind='purchase' AND reference=?",(order['id'],)).fetchone():
        if amount:ledger(c,order['user_id'],amount,'component_refund',refund['id'])
        reference='站内余额退回；'+reference
    elif amount:receipt(c,reference,'component_refund',refund['id'])
    c.execute("UPDATE component_refunds SET state='completed',amount_cents=?,reference=?,updated=? WHERE id=?",(amount,reference,int(time.time()),refund['id']))
    c.execute("UPDATE order_components SET state='refunded' WHERE order_id=? AND kind=?",(order['id'],refund['kind']))

def cancel_unstarted(c,prefix,data):
    rows=c.execute('SELECT * FROM upstream_tasks WHERE dedupe LIKE ?',(prefix+'%',)).fetchall()
    if not rows:return
    if any(r['state'] not in ('pending','cancelled') for r in rows):raise OpsError('上游任务已开始，不能直接恢复旧凭据；请先核对实际撤权结果',409)
    if data.get('confirmed') is not True:raise OpsError('请确认尚未在上游执行任何停用或轮换操作')
    for r in rows:
        if r['state']=='cancelled':continue
        if r['kind']=='membership':
            for resource in json.loads(r['resources']):
                account=c.execute('SELECT status FROM account_inventory WHERE id=?',(resource['account_id'],)).fetchone()
                if account and account['status']=='revoked':raise OpsError('账号已回收，不能直接恢复退款前状态',409)
                if resource.get('renewal_order') and c.execute("SELECT 1 FROM account_renewals WHERE order_id=? AND status='reversed'",(resource['renewal_order'],)).fetchone():raise OpsError('续费权益已回收，不能恢复',409)
        c.execute("UPDATE upstream_tasks SET state='cancelled',note='退款驳回；操作人员确认尚未执行上游变更',version=version+1,updated=? WHERE id=?",(int(time.time()),r['id']))
        c.execute('INSERT INTO upstream_task_events(task_id,state,note,created) VALUES(?,?,?,?)',(r['id'],'cancelled','退款驳回；保留任务审计记录',int(time.time())))

def reject_refund(c,order,data):
    r=c.execute("SELECT * FROM component_refunds WHERE id=? AND order_id=? AND state='requested'",(data.get('refund_id'),order['id'])).fetchone()
    if not r:raise OpsError('退款申请已变化',409)
    cancel_unstarted(c,r['id']+':',data)
    note=txt(data,'note',1000)
    c.execute("UPDATE component_refunds SET state='rejected',reference=?,updated=? WHERE id=?",(note,int(time.time()),r['id']))
    c.execute("UPDATE order_components SET state='active' WHERE order_id=? AND kind=?",(order['id'],r['kind']))

def full_refund_check(c,order):
    if c.execute("SELECT 1 FROM component_refunds WHERE order_id=? AND state='requested'",(order['id'],)).fetchone():raise OpsError('请先处理尚未完成的分项退款',409)
    if c.execute("SELECT 1 FROM upstream_tasks WHERE order_id=? AND state NOT IN ('completed','cancelled')",(order['id'],)).fetchone():raise OpsError('请先完成上游撤权任务并记录回执',409)
    return order['amount_cents']-detail(c,order['id'])['refunded_cents']

def tasks(c):
    return {'tasks':[dict(r,resources=json.loads(r['resources']),events=[dict(e) for e in c.execute('SELECT state,note,created FROM upstream_task_events WHERE task_id=? ORDER BY id',(r['id'],))]) for r in c.execute('SELECT * FROM upstream_tasks ORDER BY created DESC')]}

def update_task(c,user,data,h,directory):
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    row=c.execute('SELECT * FROM upstream_tasks WHERE id=?',(data.get('id'),)).fetchone()
    if not row or type(data.get('version')) is not int or data['version']!=row['version']:raise OpsError('任务已变化，请刷新',409)
    state=data.get('state');allowed={'pending':{'working'},'working':{'retry','completed'},'retry':{'working'}}
    if state not in allowed.get(row['state'],set()):raise OpsError('上游任务状态不能这样变更',409)
    note=txt(data,'note',1000);reference=''
    if state=='completed':
        if data.get('confirmed') is not True:raise OpsError('请确认已在供应商处执行并验证旧凭据失效')
        reference=txt(data,'receipt',1000)
        if row['kind']=='network' and row['license_id']:
            import client_authority
            license=c.execute('SELECT * FROM client_licenses WHERE id=?',(row['license_id'],)).fetchone()
            if license:
                values=client_authority._open(directory,license['id'],license['secret'])
                retired={r['fingerprint'] for r in json.loads(row['resources'])}
                remaining=[e for e in values['exits'] if exit_resources([e])[0]['fingerprint'] not in retired]
                if remaining!=values['exits']:
                    values['exits']=remaining
                    c.execute('UPDATE client_licenses SET secret=?,revision=revision+1 WHERE id=?',(client_authority._seal(directory,license['id'],values),license['id']))
    stamp=int(time.time());c.execute('UPDATE upstream_tasks SET state=?,attempts=attempts+?,receipt=?,note=?,version=version+1,updated=? WHERE id=?',(state,int(state=='working'),reference,note,stamp,row['id']))
    c.execute('INSERT INTO upstream_task_events(task_id,actor_id,state,note,created) VALUES(?,?,?,?,?)',(row['id'],user['id'],state,note,stamp))
    h.event_audit(c,user,'upstream_'+state,row['id'])
    return {'ok':True}


def effective_exits(c,license,values):
    end=network_end(c,license['order_id'])
    if end==0 or pending_network(c,license['id']):return []
    revoked=[r for t in c.execute("SELECT resources FROM upstream_tasks WHERE kind='network' AND state!='cancelled'") for r in json.loads(t['resources'])]
    return [e for e in values['exits'] if not resources_overlap(exit_resources([e]),revoked)]

def reconcile_expired(c,directory):
    import client_authority
    stamp=int(time.time());created=0
    for license in c.execute('SELECT * FROM client_licenses'):
        unavailable=False
        try:client_authority._live(c,license)
        except OpsError:unavailable=True
        if network_end(c,license['order_id'],stamp)==0:unavailable=True
        if not unavailable:continue
        values=client_authority._open(directory,license['id'],license['secret'])
        resources=exit_resources(values.get('exits',[]))
        known={r.get('fingerprint') for t in c.execute("SELECT resources FROM upstream_tasks WHERE kind='network' AND state!='cancelled'") for r in json.loads(t['resources'])}
        if not resources or all(r['fingerprint'] in known for r in resources):continue
        digest=hashlib.sha256(json.dumps(resources,sort_keys=True).encode()).hexdigest()
        key=license['id']+':expired:'+digest
        if not c.execute('SELECT 1 FROM upstream_tasks WHERE dedupe=?',(key,)).fetchone():
            queue_network(c,license,values,'授权或网络权益已失效：回收供应商凭据',key);created+=1
    return created
