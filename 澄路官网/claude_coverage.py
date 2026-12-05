"""Device-reported protection ledger. Not remote attestation or automatic indemnity."""
import base64,hashlib,json,re,time,uuid
import client_authority as authority
import client_login
import claude_refunds
from operations import OpsError,txt

def stamp():return int(time.time()*1000)
def packed(v):return json.dumps(v,sort_keys=True,separators=(',',':'),ensure_ascii=False)
def digest(v):return hashlib.sha256(packed(v).encode()).hexdigest()
def need(ok,message,code=409):
    if not ok:raise OpsError(message,code)

def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS claude_coverage_policies(
      revision INTEGER PRIMARY KEY,id TEXT UNIQUE NOT NULL,enabled INTEGER NOT NULL,
      policy TEXT NOT NULL,created_at INTEGER NOT NULL,author_id TEXT NOT NULL REFERENCES users(id));
    CREATE TABLE IF NOT EXISTS claude_coverages(
      id TEXT PRIMARY KEY,device_id TEXT NOT NULL REFERENCES client_devices(id),token_hash TEXT NOT NULL,
      user_id TEXT NOT NULL REFERENCES users(id),license_id TEXT NOT NULL REFERENCES client_licenses(id),
      order_id TEXT NOT NULL REFERENCES orders(id),account_id TEXT NOT NULL REFERENCES account_inventory(id),
      policy_id TEXT NOT NULL REFERENCES claude_coverage_policies(id),policy TEXT NOT NULL,
      request_id TEXT NOT NULL,intent TEXT NOT NULL,phase TEXT NOT NULL,reason TEXT NOT NULL,
      starts_at INTEGER NOT NULL,last_at INTEGER NOT NULL,until_at INTEGER NOT NULL,
      source_digest TEXT NOT NULL,ip TEXT NOT NULL,generation TEXT NOT NULL,
      receipt_id TEXT NOT NULL REFERENCES client_reputation_receipts(id),sequence INTEGER NOT NULL,
      last_request_id TEXT NOT NULL,last_intent TEXT NOT NULL,last_response TEXT NOT NULL,
      UNIQUE(device_id,request_id));
    CREATE INDEX IF NOT EXISTS claude_coverage_account ON claude_coverages(account_id,phase,until_at);
    CREATE TABLE IF NOT EXISTS claude_coverage_samples(
      coverage_id TEXT NOT NULL REFERENCES claude_coverages(id),sequence INTEGER NOT NULL,
      received_at INTEGER NOT NULL,until_at INTEGER NOT NULL,receipt_id TEXT NOT NULL,
      accepted INTEGER NOT NULL,reason TEXT NOT NULL,PRIMARY KEY(coverage_id,sequence));
    ''')

def policy(c):
    row=c.execute('SELECT * FROM claude_coverage_policies ORDER BY revision DESC LIMIT 1').fetchone()
    return {'revision':row['revision'],'enabled':bool(row['enabled']),'policy':json.loads(row['policy']) if row['enabled'] else None} if row else {'revision':0,'enabled':False,'policy':None}

def admin_status(c):
    # Operational projection only. Never exposes device tokens, probe IPs or receipts.
    try:financial_basis=claude_refunds.basis()
    except OpsError:financial_basis=None
    rows=c.execute('SELECT revision,id,enabled,policy,created_at FROM claude_coverage_policies ORDER BY revision DESC LIMIT 50').fetchall()
    active=c.execute("SELECT COUNT(*) FROM claude_coverages WHERE phase='monitoring' AND until_at>?",(stamp(),)).fetchone()[0]
    return {'configuration':policy(c),'configuredBasis':financial_basis,'activeRegistrations':active,
            'history':[{'revision':r['revision'],'id':r['id'],'enabled':bool(r['enabled']),'createdAt':r['created_at'],
                        'policy':json.loads(r['policy']) if r['enabled'] else None} for r in rows],
            'historyLimit':50}

def required_at(c,when):
    # Disabling or replacing today's policy cannot erase the terms in force
    # at a past incident. Equal timestamps are ordered by committed revision.
    row=c.execute('SELECT enabled FROM claude_coverage_policies WHERE created_at<=? ORDER BY created_at DESC,revision DESC LIMIT 1',(when,)).fetchone()
    return bool(row and row['enabled'])

def configure(c,user,data,h):
    need(user['role']=='admin','仅管理员可配置保障登记',403)
    need(isinstance(data,dict),'保障配置格式无效',400)
    need(set(data)<= {'revision','enabled','sampleSeconds','leaseSeconds','terms','basis','confirmed'},'保障配置包含未知字段',400)
    old=policy(c);need(type(data.get('revision')) is int and data['revision']==old['revision'],'保障配置版本已变化，请刷新')
    need(type(data.get('enabled')) is bool and data.get('confirmed') is True,'请明确确认是否启用保障登记',400)
    ident=str(uuid.uuid4());now=stamp();value={}
    previous=c.execute('SELECT MAX(created_at) FROM claude_coverage_policies').fetchone()[0]
    need(previous is None or now>=previous,'服务器时间倒退，请先校准时钟')
    if data['enabled']:
        sample=data.get('sampleSeconds');lease=data.get('leaseSeconds')
        need(type(sample) is int and 5<=sample<=300 and type(lease) is int and sample<lease<=900,'采样间隔需为 5–300 秒，登记窗口需大于采样间隔且不超过 900 秒',400)
        need(data.get('basis')==claude_refunds.basis(),'保障退款基数须与已配置的财务基数一致')
        value={'id':ident,'createdAt':now,'sampleSeconds':sample,'leaseSeconds':lease,'terms':txt(data,'terms',4000),'basis':data['basis'],
               'evidenceType':'device-reported','intervalRule':'server-received-no-backfill','stopRule':'preserve-granted-window','manualReviewRequired':True}
    c.execute('INSERT INTO claude_coverage_policies VALUES(?,?,?,?,?,?)',(old['revision']+1,ident,int(data['enabled']),packed(value),now,user['id']))
    h.event_audit(c,user,'claude_coverage_policy',ident)
    return policy(c)

def identity(c,bearer):
    return client_login.auth(c,bearer)

def context(c,d,l,order_id,account_id,now):
    need(not d['revoked'] and d['license_id']==l['id'],'设备绑定已变化',403)
    order=c.execute('SELECT * FROM orders WHERE id=? AND user_id=?',(order_id,l['user_id'])).fetchone()
    need(order and (order['renewal_of'] or order['id'])==l['order_id'] and order['status'] in authority.PAID,'保障订单不属于本机授权或正在退款',403)
    need(not c.execute("SELECT 1 FROM component_refunds WHERE order_id=? AND state!='rejected'",(order_id,)).fetchone(),'订单分项正在退款或已退回',403)
    account=c.execute("SELECT * FROM account_inventory WHERE id=? AND order_id=? AND product_id='claude'",(account_id,l['order_id'])).fetchone()
    need(account and account['status']=='assigned' and account['expires_at'] and account['expires_at']*1000>now,'Claude 账号未分配、已停用或已到期',403)
    part=c.execute("SELECT * FROM order_components WHERE order_id=? AND kind='membership' AND state='active'",(order_id,)).fetchone()
    need(part and part['starts'] is not None and part['expires'] is not None and part['starts']*1000<=now<part['expires']*1000,'需要当前有效的有限期会员权益',403)
    if order['renewal_of']:
        need(c.execute("SELECT 1 FROM account_renewals WHERE order_id=? AND account_id=? AND status='active' AND previous_expires_at<=? AND expires_at>?",(order_id,account_id,now//1000,now//1000)).fetchone(),'账号不在本次续费期限内',403)
    return order,min(part['expires']*1000,account['expires_at']*1000,(l['expires']*1000 if l['expires'] else 253402300799000))

def reputation(c,d,l,order,receipt_id,now,directory):
    row=claude_refunds.evidence(c,order,receipt_id,now,directory,milliseconds=True)
    need(row['device_id']==d['id'] and row['license_id']==l['id'],'信誉证据不属于当前设备',403)
    value=json.loads(base64.b64decode(authority._open(directory,row['id'],row['sealed_envelope'])['payload'],validate=True))
    need(re.fullmatch(r'[a-f0-9]{64}',row['source_digest'] or '') and value.get('ip'),'信誉上下文不完整')
    # A newer negative/unknown check of this profile and IP cannot be hidden
    # by replaying a passing receipt from a different report identifier.
    newer=c.execute("SELECT * FROM client_reputation_receipts WHERE device_id=? AND source_digest=? AND issued_at>=? AND verdict!='passed' ORDER BY issued_at DESC LIMIT 257",(d['id'],row['source_digest'],row['issued_at'])).fetchall()
    need(len(newer)<=256,'较新信誉记录过多，请重新检测当前出口')
    for other in newer:
        raw=authority._open(directory,other['id'],other['sealed_envelope'])
        need(authority.digest(packed(raw))==other['envelope_digest'],'信誉证据校验失败',503)
        checked=json.loads(base64.b64decode(raw['payload'],validate=True))
        need(checked.get('ip')!=value['ip'],'此出口已有较新的未通过信誉记录，请重新检测')
    return row,value['ip']

def observation(data,now):
    value=data.get('observation')
    fields={'phase','generation','exitIPv4','sourceDigest','observedAt','conflictFree','claudeReachable'}
    need(isinstance(value,dict) and set(value)==fields,'防护采样字段不完整或含额外内容',400)
    generation=authority._uuid(value['generation'])
    need(type(value['observedAt']) is int and 0<=now-value['observedAt']<=30000,'采样时间无效或过旧',400)
    need(value['phase'] in ('protected','paused','blocked','idle','unknown') and type(value['conflictFree']) is bool and type(value['claudeReachable']) is bool,'采样状态格式无效',400)
    need(isinstance(value['sourceDigest'],str) and re.fullmatch(r'[a-f0-9]{64}',value['sourceDigest']),'采样配置摘要无效',400)
    import ipaddress
    try:valid=ipaddress.IPv4Address(value['exitIPv4']).is_global
    except (ValueError,TypeError):valid=False
    need(valid,'采样出口须为公网 IPv4',400)
    return dict(value,generation=generation)

def public(row,now):
    return {'id':row['id'],'accountId':row['account_id'],'orderId':row['order_id'],'policy':json.loads(row['policy']),
            'phase':row['phase'] if row['phase']!='monitoring' or row['until_at']>now else 'expired',
            'reason':row['reason'],'startsAt':row['starts_at'],'lastReceivedAt':row['last_at'],'recordedUntil':row['until_at'],
            'sequence':row['sequence'],'receiptId':row['receipt_id'],'evidenceType':'device-reported','manualReviewRequired':True}

def envelope(directory,d,nonce,value,now):
    return authority.signed(directory,{'schema':1,'mode':authority.MODE,'topic':'claude-coverage','deviceId':d['id'],'nonce':nonce,'issuedAt':now,'expiresAt':now+60000,**value})

def enroll(c,d,l,data,directory,now):
    need(set(data)=={'requestId','policyId','accepted','orderId','accountId','receiptId','observation'},'保障登记字段无效',400)
    for key in ('orderId','accountId'):
        need(isinstance(data[key],str) and re.fullmatch(r'[A-Za-z0-9_-]{1,100}',data[key]),'保障账号或订单标识无效',400)
    authority._uuid(data['receiptId'])
    request=authority._uuid(data['requestId']);intent=digest(data)
    prior=c.execute('SELECT * FROM claude_coverages WHERE device_id=? AND request_id=?',(d['id'],request)).fetchone()
    if prior:
        need(prior['token_hash']==d['token_hash'] and prior['intent']==intent,'登记请求已用于其他内容')
        need(prior['sequence']==0,'此登记已更新，请查询当前状态')
        return json.loads(prior['last_response'])
    active=policy(c);p=active['policy']
    need(active['enabled'] and data['accepted'] is True and data['policyId']==p['id'] and now>=p['createdAt'],'请确认当前有效的保障登记条款')
    order,end=context(c,d,l,data['orderId'],data['accountId'],now)
    receipt,ip=reputation(c,d,l,order,data['receiptId'],now,directory);obs=observation(data,now)
    need(obs['phase']=='protected' and obs['conflictFree'] and obs['claudeReachable'],'防护、冲突或 Claude 入口检查未通过')
    need(obs['exitIPv4']==ip and obs['sourceDigest']==receipt['source_digest'],'出口或节点配置与信誉证据不同')
    existing=c.execute("SELECT * FROM claude_coverages WHERE account_id=? AND phase='monitoring' AND until_at>?",(data['accountId'],now)).fetchone()
    if existing:
        old=c.execute('SELECT * FROM client_devices WHERE id=?',(existing['device_id'],)).fetchone()
        if old and not old['revoked'] and old['token_hash']==existing['token_hash']:raise OpsError('此账号已有进行中的保障登记',409)
        c.execute("UPDATE claude_coverages SET phase='needs-recheck',reason='binding-changed' WHERE id=?",(existing['id'],))
    ident=str(uuid.uuid4());until=min(now+p['leaseSeconds']*1000,end,receipt['expires_at'])
    c.execute('''INSERT INTO claude_coverages VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)''',
      (ident,d['id'],d['token_hash'],l['user_id'],l['id'],order['id'],data['accountId'],p['id'],packed(p),request,intent,'monitoring','',now,now,until,receipt['source_digest'],ip,obs['generation'],receipt['id'],0,request,intent,'{}'))
    c.execute('INSERT INTO claude_coverage_samples VALUES(?,?,?,?,?,?,?)',(ident,0,now,until,receipt['id'],1,''))
    row=c.execute('SELECT * FROM claude_coverages WHERE id=?',(ident,)).fetchone();response=envelope(directory,d,request,{'coverage':public(row,now)},now)
    c.execute('UPDATE claude_coverages SET last_response=? WHERE id=?',(packed(response),ident));return response

def pulse(c,d,l,data,directory,now,stop=False):
    fields={'requestId','coverageId','sequence'}|({'reason'} if stop else {'receiptId','observation'})
    need(set(data)==fields,'保障采样字段无效',400)
    request=authority._uuid(data['requestId']);seq=data['sequence'];need(type(seq) is int and 1<=seq<=2**53-1,'采样序号无效',400)
    coverage_id=authority._uuid(data['coverageId'])
    if not stop:authority._uuid(data['receiptId'])
    row=c.execute('SELECT * FROM claude_coverages WHERE id=? AND device_id=?',(coverage_id,d['id'])).fetchone()
    need(row and row['token_hash']==d['token_hash'] and row['license_id']==l['id'],'保障登记不属于本机设备',403)
    intent=digest(data)
    if seq==row['sequence']:
        need(row['last_request_id']==request and row['last_intent']==intent,'采样序号已经用于其他内容');return json.loads(row['last_response'])
    need(seq==row['sequence']+1 and request!=row['last_request_id'],'采样顺序已变化，请刷新')
    p=json.loads(row['policy']);reason='';until=row['until_at'];receipt_id=row['receipt_id'];accepted=False
    if stop:
        need(data['reason'] in ('paused','disconnected','conflict','exit-changed','user-stopped'),'停止原因无效',400);reason=data['reason']
    else:
        obs=observation(data,now)
        if row['phase']!='monitoring':reason='needs-recheck'
        elif now<row['last_at']:reason='server-clock-reversed'
        elif now>=until:reason='sample-gap'
        elif not policy(c)['enabled'] or policy(c)['policy']['id']!=row['policy_id']:reason='policy-changed'
        elif obs['phase']!='protected' or not obs['conflictFree'] or not obs['claudeReachable']:reason='protection-unavailable'
        elif obs['generation']!=row['generation'] or obs['exitIPv4']!=row['ip'] or obs['sourceDigest']!=row['source_digest']:reason='context-changed'
        else:
            need(now-row['last_at']>=p['sampleSeconds']*1000,'采样过于频繁，请按条款间隔重试',429)
            try:
                order,end=context(c,d,l,row['order_id'],row['account_id'],now)
                receipt,ip=reputation(c,d,l,order,data['receiptId'],now,directory)
                need(ip==row['ip'] and receipt['source_digest']==row['source_digest'],'信誉上下文变化')
                until=min(now+p['leaseSeconds']*1000,end,receipt['expires_at']);receipt_id=receipt['id'];accepted=True
            except OpsError as e:
                if e.code==503:raise
                reason='eligibility-changed'
    phase='monitoring' if accepted else 'stopped' if stop else 'needs-recheck'
    c.execute('INSERT INTO claude_coverage_samples VALUES(?,?,?,?,?,?,?)',(row['id'],seq,now,until,receipt_id,int(accepted),reason))
    c.execute('UPDATE claude_coverages SET phase=?,reason=?,last_at=?,until_at=?,receipt_id=?,sequence=?,last_request_id=?,last_intent=? WHERE id=?',
              (phase,reason,now,until,receipt_id,seq,request,intent,row['id']))
    current=c.execute('SELECT * FROM claude_coverages WHERE id=?',(row['id'],)).fetchone();response=envelope(directory,d,request,{'coverage':public(current,now)},now)
    c.execute('UPDATE claude_coverages SET last_response=? WHERE id=?',(packed(response),row['id']));return response

def device_api(c,bearer,path,data,directory):
    need(isinstance(data,dict),'保障请求格式无效',400)
    d,l,_=identity(c,bearer);now=stamp()
    if path=='status':
        need(set(data)=={'nonce'},'保障状态请求无效',400);nonce=authority._uuid(data['nonce'])
        rows=c.execute('SELECT * FROM claude_coverages WHERE device_id=? AND token_hash=? ORDER BY starts_at DESC LIMIT 50',(d['id'],d['token_hash']))
        records=[public(r,now) for r in rows]
        eligible=[]
        orders=c.execute("SELECT id FROM orders WHERE user_id=? AND (id=? OR renewal_of=?) AND status IN ('paid','delivering','delivered','completed') ORDER BY created_at DESC LIMIT 100",(l['user_id'],l['order_id'],l['order_id'])).fetchall()
        accounts=c.execute("SELECT id,email FROM account_inventory WHERE order_id=? AND product_id='claude' AND status='assigned' ORDER BY created_at DESC LIMIT 100",(l['order_id'],)).fetchall()
        for order in orders:
            for account in accounts:
                try:_,end=context(c,d,l,order['id'],account['id'],now)
                except OpsError:continue
                eligible.append({'orderId':order['id'],'accountId':account['id'],'email':account['email'],'expiresAt':end})
                if len(eligible)>=100:break
            if len(eligible)>=100:break
        return envelope(directory,d,nonce,{'configuration':policy(c),'coverages':records,'eligibleAccounts':eligible},now)
    if path=='enroll':return enroll(c,d,l,data,directory,now)
    if path in ('pulse','stop'):return pulse(c,d,l,data,directory,now,stop=path=='stop')
    raise OpsError('保障接口不存在',404)

def order_history(c,order_id):
    return [public(r,stamp()) for r in c.execute('SELECT * FROM claude_coverages WHERE order_id=? ORDER BY starts_at DESC LIMIT 50',(order_id,))]

def evidence(c,order,account_id,receipt_id,ident,occurred):
    row=c.execute('SELECT * FROM claude_coverages WHERE id=? AND user_id=? AND order_id=? AND account_id=?',(ident,order['user_id'],order['id'],account_id)).fetchone()
    need(row,'保障时段不属于此订单与账号')
    sample=c.execute('SELECT * FROM claude_coverage_samples WHERE coverage_id=? AND accepted=1 AND receipt_id=? AND received_at<=? AND until_at>? ORDER BY sequence DESC LIMIT 1',(ident,receipt_id,occurred,occurred)).fetchone()
    need(sample,'事发时间或信誉回执不在已留存采样窗口内；不会补记离线时段')
    return {'coverageId':ident,'policyId':row['policy_id'],'policy':json.loads(row['policy']),'sequence':sample['sequence'],
            'receivedAt':sample['received_at'],'recordedUntil':sample['until_at'],'receiptId':receipt_id,'evidenceType':'device-reported','manualReviewRequired':True}
