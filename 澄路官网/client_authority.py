"""Website-owned desktop entitlements. No payment settlement or local test grants."""
import base64, hashlib, ipaddress, json, os, re, secrets, time, uuid
from pathlib import Path
import account_vault
import service_lifecycle
import client_reputation
from operations import OpsError

PAID = ('paid', 'delivering', 'delivered', 'completed')
MODE = 'website-managed'

def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS client_licenses(
      id TEXT PRIMARY KEY,order_id TEXT UNIQUE NOT NULL REFERENCES orders(id),
      user_id TEXT NOT NULL REFERENCES users(id),code_hash TEXT UNIQUE NOT NULL,
      secret TEXT NOT NULL,key_id TEXT NOT NULL,enabled INTEGER NOT NULL DEFAULT 1,
      starts INTEGER NOT NULL,expires INTEGER,revision INTEGER NOT NULL DEFAULT 1,
      installation TEXT,created INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS client_devices(
      id TEXT PRIMARY KEY,license_id TEXT UNIQUE NOT NULL REFERENCES client_licenses(id),
      token_hash TEXT UNIQUE NOT NULL,secret TEXT NOT NULL,request_key TEXT NOT NULL,
      retry_until INTEGER NOT NULL,last_seen INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS client_renewals(
      order_id TEXT PRIMARY KEY REFERENCES orders(id),license_id TEXT NOT NULL REFERENCES client_licenses(id),
      prior_expires INTEGER NOT NULL,new_expires INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS client_feedback(
      device_id TEXT NOT NULL REFERENCES client_devices(id),request_id TEXT NOT NULL,
      ticket_id TEXT NOT NULL REFERENCES tickets(id),PRIMARY KEY(device_id,request_id));
    CREATE TABLE IF NOT EXISTS client_usage(
      device_id TEXT NOT NULL REFERENCES client_devices(id),session_id TEXT NOT NULL,day TEXT NOT NULL,
      upload INTEGER NOT NULL,download INTEGER NOT NULL,PRIMARY KEY(device_id,session_id,day));
    CREATE TABLE IF NOT EXISTS client_reputation_receipts(
      id TEXT PRIMARY KEY,device_id TEXT NOT NULL REFERENCES client_devices(id),
      license_id TEXT NOT NULL REFERENCES client_licenses(id),user_id TEXT NOT NULL REFERENCES users(id),
      order_id TEXT NOT NULL REFERENCES orders(id),revision INTEGER NOT NULL,
      report_id TEXT NOT NULL,source_digest TEXT NOT NULL,route TEXT NOT NULL,
      verdict TEXT NOT NULL,issued_at INTEGER NOT NULL,expires_at INTEGER NOT NULL,
      envelope_digest TEXT NOT NULL,sealed_envelope TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS client_reputation_by_report
      ON client_reputation_receipts(device_id,report_id,issued_at);
    ''')

def require_enabled():
    if os.environ.get('CHENGLU_CLIENT_AUTHORITY') != '1':
        raise OpsError('官网客户端授权尚未启用，请先完成部署配置',503)

def delivery_check(c,order,directory):
    """Check configured entitlements; never claim the network was live-tested."""
    skus=[p.get('sku','') for p in json.loads(order['products'])]
    initial={'software-lifetime','bundle-pro','bundle-max'}
    renewals={'renew-pro-month','renew-pro-quarter','renew-max-month','renew-max-quarter'}
    if not any(x in initial|renewals for x in skus):return
    if os.environ.get('CHENGLU_CLIENT_AUTHORITY')!='1':
        if os.environ.get('CHENGLU_PRODUCTION')=='1':require_enabled()
        return  # Isolated legacy fixtures retain their explicitly local workflow.
    parent=order['renewal_of'] if any(x in renewals for x in skus) else order['id']
    row=c.execute('SELECT * FROM client_licenses WHERE order_id=? AND user_id=?',(parent,order['user_id'])).fetchone()
    if not row:raise OpsError('客户端交付未就绪：请先为原订单开通授权',409)
    _live(c,row)
    if any(x in renewals for x in skus) and not c.execute('SELECT 1 FROM client_renewals WHERE order_id=? AND license_id=?',(order['id'],row['id'])).fetchone():
        raise OpsError('客户端交付未就绪：本次续费尚未接续授权期限',409)
    if any(x in renewals or x.startswith('bundle-') for x in skus):
        exits=service_lifecycle.effective_exits(c,row,_open(directory,row['id'],row['secret']))
        if not exits:raise OpsError('网络交付未就绪：尚未给此授权配置固定出口；配置后仍须实测',409)

def _key(directory,purpose=b'chenglu-desktop-authority-v1'):
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    from cryptography.hazmat.primitives import hashes
    return HKDF(algorithm=hashes.SHA256(),length=32,salt=None,info=purpose).derive(account_vault.read_key(directory))

def public_key(directory):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    from cryptography.hazmat.primitives import serialization
    return Ed25519PrivateKey.from_private_bytes(_key(directory)).public_key().public_bytes(serialization.Encoding.PEM,serialization.PublicFormat.SubjectPublicKeyInfo).decode()

def signed(directory,value):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    raw=json.dumps(value,separators=(',',':'),ensure_ascii=False).encode()
    return {'payload':base64.b64encode(raw).decode(),'signature':base64.b64encode(Ed25519PrivateKey.from_private_bytes(_key(directory)).sign(raw)).decode(),'keyId':hashlib.sha256(public_key(directory).encode()).hexdigest()[:16]}

def _seal(directory,ident,value):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    nonce=secrets.token_bytes(12)
    return base64.b64encode(nonce+AESGCM(_key(directory,b'chenglu-desktop-storage-v1')).encrypt(nonce,json.dumps(value).encode(),ident.encode())).decode()

def _open(directory,ident,value):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    try:
        raw=base64.b64decode(value,validate=True)
        return json.loads(AESGCM(_key(directory,b'chenglu-desktop-storage-v1')).decrypt(raw[:12],raw[12:],ident.encode()))
    except Exception:raise OpsError('授权密钥与记录不匹配，请恢复配套备份',503)

def digest(value):return hashlib.sha256(value.encode()).hexdigest()
def _text(value,limit=200):
    if not isinstance(value,str) or not value or len(value)>limit or any(ord(x)<32 for x in value):raise OpsError('授权参数格式不正确')
    return value
def _uuid(value):
    try:return str(uuid.UUID(value))
    except (ValueError,TypeError,AttributeError):raise OpsError('请求标识格式不正确')

def _nonce(value):
    # A challenge is echoed byte-for-byte; Swift emits uppercase UUID strings.
    _uuid(value)
    return value

def _live(c,license,stamp=None,allow_expired=False):
    stamp=int(time.time()) if stamp is None else stamp
    if not license or not license['enabled'] or license['starts']>stamp or (not allow_expired and license['expires'] is not None and license['expires']<=stamp):raise OpsError('客户端授权已停用或到期',403)
    order=c.execute('SELECT status FROM orders WHERE id=?',(license['order_id'],)).fetchone()
    if not order or order['status'] not in PAID:raise OpsError('订单尚未收款或已进入退款流程',403)
    if service_lifecycle.blocked(c,license['order_id'],'software'):raise OpsError('软件分项正在退款或已退回',403)
    # A refunded renewal must never silently retain its extension.
    for renewal in c.execute('SELECT r.*,o.status FROM client_renewals r JOIN orders o ON o.id=r.order_id WHERE license_id=?',(license['id'],)):
        if not service_lifecycle.components(c,license['order_id']) and renewal['status'] not in PAID:raise OpsError('续费订单已变化，请联系商家核对授权期限',403)
    return license

def metadata(c,row):
    try:_live(c,row);active=True
    except OpsError:active=False
    device=c.execute("SELECT id,last_seen FROM client_devices WHERE license_id=? AND request_key!=''",(row['id'],)).fetchone()
    return {k:row[k] for k in ('id','order_id','starts','expires','revision','enabled')}|{'active':active,'device':dict(device) if device else None,'network_expires':service_lifecycle.network_end(c,row['order_id']),'upstream_pending':service_lifecycle.pending_network(c,row['id'])}

def listing(c,user):
    require_enabled()
    rows=c.execute('SELECT * FROM client_licenses'+('' if user['role']=='admin' else ' WHERE user_id=?')+' ORDER BY created DESC',() if user['role']=='admin' else (user['id'],))
    return {'licenses':[metadata(c,r) for r in rows]}

def issue(c,user,data,directory,h):
    require_enabled()
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    order=c.execute('SELECT * FROM orders WHERE id=?',(data.get('order_id'),)).fetchone()
    if not order or order['status'] not in PAID:raise OpsError('只能为已核实收款的订单开通授权',409)
    existing=c.execute('SELECT * FROM client_licenses WHERE order_id=?',(order['id'],)).fetchone()
    if existing:return {'license':metadata(c,existing),'duplicate':True}
    products=json.loads(order['products']);skus=[p.get('sku') for p in products]
    supported={'software-lifetime':None,'bundle-pro':30,'bundle-max':30}
    if len(skus)!=1 or skus[0] not in supported:raise OpsError('此订单不是软件或全套套餐，请使用对应套餐订单',409)
    if data.get('confirmed') is not True:raise OpsError('请确认方案中的客户端权益及期限')
    stamp=int(time.time());days=supported[skus[0]];ident=str(uuid.uuid4());code='CL-'+secrets.token_hex(24).upper()
    service_lifecycle.payment_check(c,order)
    service_lifecycle.start(c,order['id'],stamp)
    if service_lifecycle.components(c,order['id']):days=None
    values={'code':code,'exits':[]}
    c.execute('INSERT INTO client_licenses(id,order_id,user_id,code_hash,secret,key_id,starts,expires,created) VALUES(?,?,?,?,?,?,?,?,?)',(ident,order['id'],order['user_id'],digest(code),_seal(directory,ident,values),account_vault.key_id(account_vault.read_key(directory)),stamp,stamp+days*86400 if days else None,stamp))
    h.event_audit(c,user,'client_license_issued',order['id'])
    return {'license':metadata(c,c.execute('SELECT * FROM client_licenses WHERE id=?',(ident,)).fetchone())}

def reveal(c,user,data,directory):
    require_enabled()
    row=c.execute('SELECT * FROM client_licenses WHERE id=? AND user_id=?',(data.get('id'),user['id'])).fetchone()
    _live(c,row)
    return {'code':_open(directory,row['id'],row['secret'])['code'],'expires_at':int(time.time())+60}

def admin_update(c,user,data,directory,h):
    require_enabled()
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    row=c.execute('SELECT * FROM client_licenses WHERE id=?',(data.get('id'),)).fetchone()
    if not row:raise OpsError('授权不存在',404)
    if type(data.get('revision')) is not int or data['revision']!=row['revision']:raise OpsError('授权已变化，请刷新',409)
    action=data.get('action');values=_open(directory,row['id'],row['secret'])
    if action=='disable':
        service_lifecycle.queue_network(c,row,values,'停用授权',row['id']+':disable:'+str(row['revision']))
        c.execute('UPDATE client_licenses SET enabled=0,revision=revision+1 WHERE id=?',(row['id'],))
    elif action=='recover':
        _live(c,row)
        if data.get('confirmed') is not True:raise OpsError('请确认客户身份及旧设备已停止使用')
        service_lifecycle.queue_network(c,row,values,'换机或恢复：轮换旧线路凭据',row['id']+':recover:'+str(row['revision']))
        values['exits']=[]
        code='CL-'+secrets.token_hex(24).upper();values['code']=code
        c.execute("UPDATE client_devices SET token_hash=?,secret='',request_key='',retry_until=0 WHERE license_id=?",(digest(secrets.token_urlsafe(32)),row['id']))
        c.execute('UPDATE client_licenses SET installation=NULL,code_hash=?,secret=?,revision=revision+1 WHERE id=?',(digest(code),_seal(directory,row['id'],values),row['id']))
    elif action=='renew':
        _live(c,row,allow_expired=True)
        renewal=c.execute('SELECT * FROM orders WHERE id=? AND user_id=?',(data.get('order_id'),row['user_id'])).fetchone()
        if not renewal or renewal['status'] not in PAID or renewal['renewal_of']!=row['order_id'] or (row['expires'] is None and not service_lifecycle.components(c,row['order_id'])):raise OpsError('请选择关联原订单且已收款的续费订单',409)
        if c.execute('SELECT 1 FROM client_renewals WHERE order_id=?',(renewal['id'],)).fetchone():raise OpsError('该续费订单已经处理',409)
        skus=[p.get('sku') for p in json.loads(renewal['products'])];days={'renew-pro-month':30,'renew-pro-quarter':90,'renew-max-month':30,'renew-max-quarter':90}.get(skus[0] if len(skus)==1 else '')
        original=[p.get('sku') for p in json.loads(c.execute('SELECT products FROM orders WHERE id=?',(row['order_id'],)).fetchone()[0])]
        if not days or ('pro' in skus[0]) != (original==['bundle-pro']):raise OpsError('续费档位与原套餐不一致',409)
        split=bool(service_lifecycle.components(c,row['order_id']))
        if split and not service_lifecycle.components(c,renewal['id']):raise OpsError('续费订单须在付款前确认分项金额',409)
        previous=service_lifecycle.network_end(c,row['order_id']) if split else row['expires']
        stamp=max(int(time.time()),previous or 0);expires=stamp+days*86400
        if split:service_lifecycle.start(c,renewal['id'],stamp)
        c.execute('INSERT INTO client_renewals VALUES(?,?,?,?)',(renewal['id'],row['id'],previous or 0,expires))
        c.execute('UPDATE client_licenses SET expires=?,revision=revision+1 WHERE id=?',(None if split else expires,row['id']))
    elif action=='exits':
        _live(c,row)
        exits=data.get('exits')
        if not isinstance(exits,list) or len(exits)>1:raise OpsError('首期每份授权最多分配一个固定出口')
        for e in exits:
            if not isinstance(e,dict) or set(e)!={'name','expectedIPv4','provider'}:raise OpsError('出口字段不正确')
            _text(e['name'],100)
            try:ip=ipaddress.ip_address(e['expectedIPv4']);valid=ip.version==4 and ip.is_global
            except ValueError:valid=False
            if not valid:raise OpsError('需要固定的公网 IPv4')
            validate_provider(e['provider'])
            e['id']=str(uuid.uuid4());e['testOnly']=False
        if exits and data.get('confirmed') is not True:raise OpsError('请确认出口所有权、凭据及分配对象；客户端仍须检测')
        if exits:
            resources=service_lifecycle.exit_resources(exits)
            # Shared egress IP is valid; authentication must be independently owned.
            # Include disabled licenses: hiding an assignment is not upstream revocation.
            for other in c.execute('SELECT * FROM client_licenses WHERE id!=?',(row['id'],)):
                old=service_lifecycle.exit_resources(_open(directory,other['id'],other['secret']).get('exits',[]))
                if service_lifecycle.resources_overlap(resources,old):raise OpsError('节点凭据仍属于另一份授权，请使用逐用户独立凭据',409)
            if service_lifecycle.resources_overlap(resources,service_lifecycle.exit_resources(values.get('exits',[]))):raise OpsError('替换线路需要独立新凭据；不能仅改名或复用旧节点',409)
            service_lifecycle.check_new_exits(c,exits)
            if service_lifecycle.pending_network(c,row['id']):raise OpsError('请先完成旧线路撤权任务，再配置新凭据',409)
        service_lifecycle.queue_network(c,row,values,'替换或移除出口：撤销旧凭据',row['id']+':exits:'+str(row['revision']))
        values['exits']=exits
        c.execute('UPDATE client_licenses SET secret=?,revision=revision+1 WHERE id=?',(_seal(directory,row['id'],values),row['id']))
    else:raise OpsError('不支持的授权操作')
    h.event_audit(c,user,'client_license_'+action,row['id'])
    return {'license':metadata(c,c.execute('SELECT * FROM client_licenses WHERE id=?',(row['id'],)).fetchone())}

def validate_provider(provider):
    if not isinstance(provider,dict) or set(provider)!={'proxies'} or not isinstance(provider['proxies'],list) or not 1<=len(provider['proxies'])<=32:raise OpsError('请提供包含 1–32 条节点的 JSON 配置')
    fields={'name','type','server','port','password','username','cipher','udp','tls','uuid','sni','servername','network','flow','client-fingerprint','skip-cert-verify'}
    names=set()
    for p in provider['proxies']:
        if not isinstance(p,dict) or not set(p)<=fields or p.get('type') not in ('ss','socks5','http','trojan','vmess','vless'):raise OpsError('节点含不支持的协议或扩展字段')
        for k,v in p.items():
            if k=='skip-cert-verify':
                if v is not False:raise OpsError('自营线路不能跳过服务器证书验证')
            elif k in ('udp','tls'):
                if type(v) is not bool:raise OpsError('节点开关必须为布尔值')
            elif k=='port':
                if type(v) is not int or not 1<=v<=65535:raise OpsError('节点端口不正确')
            else:_text(v,8192)
        name=p.get('name');host=p.get('server','')
        if not name or name in names or len(name)>100 or not re.fullmatch(r'[A-Za-z0-9.-]{1,253}',host) or 'port' not in p:raise OpsError('节点名称或地址不正确')
        required={'username','password'} if p['type'] in ('http','socks5') else {'uuid'} if p['type'] in ('vmess','vless') else {'password'}
        if any(not isinstance(p.get(k),str) or not p[k].strip() or len(p[k])>4096 for k in required):raise OpsError('自营线路需要完整的逐用户接入凭据')
        if any(k in p and k not in required for k in ('username','password','uuid')):raise OpsError('节点包含不适用于此协议的凭据字段')
        if 'uuid' in required:
            try:parsed=uuid.UUID(p['uuid'])
            except ValueError:raise OpsError('节点 UUID 不正确')
            if str(parsed)!=p['uuid'].lower():raise OpsError('节点 UUID 必须为标准格式')
        if p['type']=='ss' and not p.get('cipher'):raise OpsError('Shadowsocks 节点需要 cipher')
        names.add(name)

def activate(c,data,directory):
    require_enabled();code=_text(data.get('code'),100);installation=_text(data.get('installation'),100);request=_uuid(data.get('requestKey'))
    if not re.fullmatch(r'mac-[a-f0-9]{64}',installation):raise OpsError('请在澄路 Mac 客户端激活')
    row=_live(c,c.execute('SELECT * FROM client_licenses WHERE code_hash=?',(digest(code),)).fetchone())
    user=c.execute('SELECT role FROM users WHERE id=?',(row['user_id'],)).fetchone()
    if not user or user['role']!='customer' or c.execute('SELECT 1 FROM client_customer_status WHERE user_id=? AND banned!=0',(row['user_id'],)).fetchone():raise OpsError('所属客户已封禁或不可用',403)
    if row['installation'] and row['installation']!=installation:raise OpsError('授权已绑定其他电脑，请联系商家换机',409)
    stamp=int(time.time());device=c.execute('SELECT * FROM client_devices WHERE license_id=?',(row['id'],)).fetchone()
    if device and device['request_key']:
        if device['revoked']:raise OpsError('设备已撤销，请联系商家恢复',403)
        if device['request_key']==request and device['retry_until']>=stamp:return _open(directory,device['id'],device['secret'])
        raise OpsError('此授权已激活；重装或遗失凭据请联系商家恢复',409)
    ident=device['id'] if device else str(uuid.uuid4());token=secrets.token_urlsafe(32);result={'deviceId':ident,'deviceToken':token}
    # Native activation can run while ordinary traffic is blocked. Bind the
    # delivered credential to this exact code, machine and idempotent attempt;
    # the client verifies it before storing anything in Keychain.
    result['receipt']=signed(directory,{'schema':1,'mode':MODE,'topic':'device-activation',
        'deviceId':ident,'tokenHash':digest(token),'installation':installation,
        'requestKey':request,'codeHash':digest(code),'licenseId':row['id'],
        'issuedAt':stamp*1000,'expiresAt':min(stamp+300,row['expires'] or stamp+300)*1000})
    c.execute('UPDATE client_licenses SET installation=? WHERE id=?',(installation,row['id']))
    c.execute('INSERT INTO client_devices(id,license_id,token_hash,secret,request_key,retry_until,last_seen) VALUES(?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET token_hash=excluded.token_hash,secret=excluded.secret,request_key=excluded.request_key,retry_until=excluded.retry_until,last_seen=excluded.last_seen,revoked=0',(ident,row['id'],digest(token),_seal(directory,ident,result),request,stamp+300,stamp))
    return result

def device(c,bearer,require_active=True):
    require_enabled();_text(bearer,200)
    d=c.execute('SELECT * FROM client_devices WHERE token_hash=?',(digest(bearer),)).fetchone()
    if not d:raise OpsError('设备凭据已失效',401)
    if 'revoked' in d.keys() and d['revoked']:raise OpsError('设备已撤销',403)
    row=c.execute('SELECT * FROM client_licenses WHERE id=?',(d['license_id'],)).fetchone()
    if require_active:_live(c,row)
    c.execute('UPDATE client_devices SET last_seen=? WHERE id=?',(int(time.time()),d['id']))
    return d,row

def device_api(c,bearer,path,data,directory,reputation=None):
    d,l=device(c,bearer,require_active=path not in ('notifications','line-feedback'));stamp=int(time.time()*1000);end=min(stamp+300000,l['expires']*1000 if l['expires'] else stamp+300000)
    if path=='network-status':
        import ingress_authority
        return ingress_authority.device_status(c,d,l,directory,data.get('nonce'))
    values=_open(directory,l['id'],l['secret'])
    network_end=service_lifecycle.network_end(c,l['order_id'])
    if network_end is not None:
        if not network_end:values['exits']=[]
        else:end=min(end,network_end*1000)
    values['exits']=service_lifecycle.effective_exits(c,l,values)
    import ingress_authority
    values['exits']=ingress_authority.deliverable(c,values['exits'])
    base={'schema':1,'mode':MODE,'deviceId':d['id'],'issuedAt':stamp,'expiresAt':end}
    if path=='line-feedback':
        request=_uuid(data.get('requestId'))
        existing=c.execute('SELECT ticket_id FROM client_feedback WHERE device_id=? AND request_id=?',(d['id'],request)).fetchone()
        if existing:return {'ticketId':existing['ticket_id']}
        count=data.get('sampleCount');switched=data.get('switched');exit_id=data.get('exitId')
        if type(count) is not int or not 0<=count<=100000 or type(switched) is not bool:raise OpsError('反馈参数无效')
        original=_open(directory,l['id'],l['secret'])
        if exit_id is not None and _uuid(exit_id) not in [x['id'] for x in original['exits']]:raise OpsError('反馈出口不属于当前设备',403)
        if c.execute("SELECT COUNT(*) FROM client_feedback f JOIN tickets t ON t.id=f.ticket_id WHERE f.device_id=? AND t.created_at>?",(d['id'],int(time.time())-3600)).fetchone()[0]>=6:raise OpsError('反馈已收到，请在官网工单补充说明',429)
        ticket=str(uuid.uuid4());seconds=int(time.time())
        c.execute('INSERT INTO tickets VALUES(?,?,?,?,?,?,?)',(ticket,l['user_id'],l['order_id'],'客户端线路反馈','open',seconds,seconds))
        body='客户端提交线路反馈；样本数：'+str(count)+'；是否切换：'+('是' if switched else '否')+'。此为客户设备报告，尚未由服务端验证；请补充发生时间与现象。'
        c.execute('INSERT INTO messages(ticket_id,user_id,body,created_at) VALUES(?,?,?,?)',(ticket,l['user_id'],body,seconds))
        c.execute('INSERT INTO client_feedback VALUES(?,?,?)',(d['id'],request,ticket))
        return {'ticketId':ticket}
    if path=='config':return signed(directory,base|{'revision':l['revision'],'licenseId':l['id'],'exits':values['exits']})
    if path=='notifications':
        import network_notices
        nonce=_nonce(data.get('nonce'));after=data.get('after')
        if after is not None and (type(after) is not int or after<0):raise OpsError('通知游标无效')
        rows=c.execute("SELECT m.id FROM messages m JOIN tickets t ON t.id=m.ticket_id JOIN users u ON u.id=m.user_id WHERE t.user_id=? AND u.role='admin' ORDER BY m.id",(l['user_id'],)).fetchall()
        latest=rows[-1]['id'] if rows else 0;reset=after is not None and after>latest
        events=[] if after is None or reset else [r for r in rows if r['id']>after][:100]
        try:_live(c,l);active=True
        except OpsError:active=False
        return signed(directory,base|{'topic':'device-notifications','network':network_notices.feed(c,l['user_id'],data.get('afterNetwork')),'nonce':nonce,'expiresAt':stamp+60000,'latestSequence':latest,'nextSequence':latest if after is None or reset else events[-1]['id'] if events else after,'reset':reset,'items':[{'id':str(uuid.uuid5(uuid.NAMESPACE_URL,'chenglu-message:'+str(r['id']))),'sequence':r['id'],'kind':'ticket_reply'} for r in events],'license':{'id':l['id'],'expiresAt':l['expires']*1000 if l['expires'] else None,'active':active}})
    if path in ('reputation','screening-reputation'):
        validate_reputation_request(values,data,screening=path=='screening-reputation')
        evidence=client_reputation.receipt_evidence(reputation or {'verdict':'unknown','reason':'尚未进行真实信誉查询。'})
        if evidence.get('validUntil',stamp+1)<=stamp:
            evidence={'verdict':'unknown','reason':'信誉检测证据已过期，需要复检。'}
        ident=str(uuid.uuid4())
        value=evidence|base|{'topic':'claude-screening','id':ident,'reportId':_uuid(data.get('reportId')),'sourceDigest':data['sourceDigest'],'ip':data['ip'],'evidenceMode':'live','expiresAt':min(l['expires']*1000 if l['expires'] else stamp+86400000,stamp+(30000 if evidence['verdict']=='unknown' else 86400000),evidence.get('validUntil',stamp+86400000))}
        envelope=signed(directory,value)
        # Same transaction as the post-query authorization check. A receipt is
        # not returned unless its encrypted server evidence has been persisted.
        c.execute('INSERT INTO client_reputation_receipts VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
            (ident,d['id'],l['id'],l['user_id'],l['order_id'],l['revision'],value['reportId'],
             value['sourceDigest'],path,value['verdict'],stamp,value['expiresAt'],
             digest(json.dumps(envelope,sort_keys=True,separators=(',',':'))),_seal(directory,ident,envelope)))
        return envelope
    if path=='preparation':
        nonce=_nonce(data.get('nonce'))
        installation=data.get('installation')
        if installation is not None and (not isinstance(installation,str) or not re.fullmatch(r'mac-[a-f0-9]{64}',installation) or installation!=l['installation']):
            raise OpsError('授权已绑定其他电脑，请联系商家核对设备',403)
        products=json.loads(c.execute('SELECT products FROM orders WHERE id=?',(l['order_id'],)).fetchone()[0]);required=any(p.get('sku','').startswith('bundle-') for p in products)
        assigned=bool(c.execute("SELECT 1 FROM account_inventory WHERE order_id=? AND status='assigned' AND expires_at>?",(l['order_id'],int(time.time()))).fetchone()) if required else False
        if service_lifecycle.blocked(c,l['order_id'],'membership'):assigned=False;required=False
        return signed(directory,base|{'topic':'device-preparation','nonce':nonce,'installation':l['installation'],'expiresAt':min(end,stamp+60000),'license':{'id':l['id'],'expiresAt':l['expires']*1000 if l['expires'] else None},'accountRequired':required,'accountAssigned':assigned,'availableExits':len(values['exits'])})
    if path=='usage':
        session=_text(data.get('sessionId'),100);day=data.get('day','');license_id=data.get('licenseId')
        if not re.fullmatch(r'[A-Za-z0-9-]+',session) or not isinstance(day,str) or (day and not re.fullmatch(r'\d{4}-\d{2}-\d{2}',day)) or (license_id is not None and license_id!=l['id']):raise OpsError('流量归属无效')
        for k in ('upload','download'):
            if type(data.get(k)) is not int or not 0<=data[k]<=10**15:raise OpsError('流量计数无效')
        c.execute('INSERT INTO client_usage VALUES(?,?,?,?,?) ON CONFLICT(device_id,session_id,day) DO UPDATE SET upload=MAX(upload,excluded.upload),download=MAX(download,excluded.download)',(d['id'],session,day,data['upload'],data['download']))
        return {'receipt':signed(directory,{'schema':1,'topic':'usage-receipt','deviceId':d['id'],'sessionId':session,'upload':data['upload'],'download':data['download'],'day':data.get('day'),'licenseId':license_id})}
    raise OpsError('此客户端功能尚未接入官网后台',503)

def validate_reputation_request(values,data,screening=False):
    _uuid(data.get('reportId'))
    if not isinstance(data.get('sourceDigest'),str) or not re.fullmatch(r'[a-f0-9]{64}',data['sourceDigest']):raise OpsError('节点配置摘要无效')
    if not isinstance(data.get('ip'),str):raise OpsError('只能检测公网 IPv4')
    import ipaddress
    try:
        ip=ipaddress.IPv4Address(data.get('ip'))
        if not ip.is_global:raise ValueError()
    except (ValueError,TypeError,ipaddress.AddressValueError):raise OpsError('只能检测公网 IPv4')
    if not screening and data.get('ip') not in [e['expectedIPv4'] for e in values['exits']]:raise OpsError('只能查询本授权已分配的固定出口',403)

def reputation_scope(c,bearer,data,directory,screening=False):
    # Recheck customer and device revocation both before and after the external lookup.
    from client_login import auth
    d,l,_=auth(c,bearer);values=_open(directory,l['id'],l['secret']);values['exits']=service_lifecycle.effective_exits(c,l,values);validate_reputation_request(values,data,screening=screening)
    return d['id'],l['id'],l['revision']
