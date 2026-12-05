"""One database-owned catalogue/content source for storefront, checkout and administration."""
import copy,json,time
from pathlib import Path
from operations import OpsError,txt
ROOT=Path(__file__).resolve().parent
PUBLIC_SETTINGS=('contactUrl','contactLabel','macDownloadUrl','windowsDownloadUrl','clientVersion')
TEXT_LIMITS={'heroTitle':80,'heroHighlight':80,'hero':2000,'featuresLead':1000,'shopLead':1000,'goodsLead':1000,'noticeTitle':120,'noticeBody':4000}

def initialize(c):
    c.execute("""CREATE TABLE IF NOT EXISTS support_requests(
      user_id TEXT NOT NULL REFERENCES users(id),request_key TEXT NOT NULL,
      fingerprint TEXT NOT NULL,ticket_id TEXT NOT NULL REFERENCES tickets(id),
      PRIMARY KEY(user_id,request_key))""")

def read(c,kind):
    row=c.execute('SELECT value FROM settings WHERE key=?',('storefront.'+kind,)).fetchone()
    if row:return json.loads(row['value'])
    file='catalog.json' if kind=='catalog' else 'storefront-content.json'
    return {'revision':1,'value':json.loads((ROOT/'dist'/file).read_text())}

def write(c,user,kind,value,revision,h):
    current=read(c,kind)
    if type(revision) is not int or revision!=current['revision']:raise OpsError('前台配置已被其他操作更新，请重新打开后再保存',409)
    record={'revision':revision+1,'value':value,'updated_at':int(time.time())}
    c.execute('INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value',('storefront.'+kind,json.dumps(record,ensure_ascii=False)))
    h.event_audit(c,user,'storefront_'+kind+'_updated','site')
    return record

def catalog(c,public=False):
    doc=read(c,'catalog');value=copy.deepcopy(doc['value'])
    active={r['id'] for r in c.execute('SELECT id FROM products WHERE active=1')}
    for group in value['items']:
        group['visible']=group.get('visible',True)
        group['product_active']=group['product_id'] in active
        # Reference-site stock figures are not this business's inventory.
        for variant in group['variants']:variant.pop('reference_stock',None)
        group.pop('reference_delivery',None)
    if public:value['items']=[g for g in value['items'] if g['visible'] and g['product_active']]
    return dict(value,revision=doc['revision'])

def public(c):
    content=read(c,'content')
    return {'catalog':catalog(c,True),'content':content['value'],'content_revision':content['revision'],
            'settings':{r['key']:r['value'] for r in c.execute('SELECT * FROM settings') if r['key'] in PUBLIC_SETTINGS}}

def admin(c):
    return {'catalog':catalog(c),'content':read(c,'content'),'settings':public(c)['settings']}

def update_group(c,user,data,h):
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    doc=read(c,'catalog');value=copy.deepcopy(doc['value']);group=next((g for g in value['items'] if g['id']==data.get('id')),None)
    if not group:raise OpsError('商品组不存在',404)
    name=txt(data,'name',80);description=txt(data,'description',2000,False)
    if type(data.get('visible')) is not bool:raise OpsError('展示状态无效')
    variants=data.get('variants');expected={v['id'] for v in group['variants']}
    if not isinstance(variants,list) or len(variants)!=len(expected) or not all(isinstance(v,dict) for v in variants) or {v.get('id') for v in variants}!=expected:raise OpsError('请完整填写此商品的已有套餐')
    for v in variants:
        if set(v)!={'id','label','price_cents','available'}:raise OpsError('套餐字段不正确')
        label=txt(v,'label',80);price=v['price_cents']
        if price is not None and (type(price) is not int or not 1<=price<=100000000):raise OpsError('售价须为 1 分至 100 万元，或留空待确认')
        if type(v['available']) is not bool or v['available'] and price is None:raise OpsError('开放下单的套餐必须有有效售价')
        old=next(x for x in group['variants'] if x['id']==v['id']);old.update(label=label,price_cents=price,available=v['available'])
    group.update(name=name,description=description,visible=data['visible'])
    # Explicitly making a group visible revives its underlying product when needed.
    if data['visible']:c.execute('UPDATE products SET active=1 WHERE id=?',(group['product_id'],))
    saved=write(c,user,'catalog',value,data.get('revision'),h)
    return {'revision':saved['revision']}

def update_content(c,user,data,h):
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    value=data.get('content')
    if not isinstance(value,dict) or set(value)!=set(TEXT_LIMITS)|{'noticeEnabled','faqs'}:raise OpsError('前台内容字段不完整')
    clean={k:txt(value,k,limit,k in ('heroTitle','heroHighlight')) for k,limit in TEXT_LIMITS.items()}
    if type(value['noticeEnabled']) is not bool:raise OpsError('公告状态无效')
    if value['noticeEnabled'] and (not clean['noticeTitle'] or not clean['noticeBody']):raise OpsError('发布公告需填写标题和正文')
    faqs=value['faqs']
    if not isinstance(faqs,list) or len(faqs)>30:raise OpsError('最多可配置 30 条问答')
    cleaned=[]
    for item in faqs:
        if not isinstance(item,dict) or set(item)!={'question','answer'}:raise OpsError('问答字段不正确')
        cleaned.append({'question':txt(item,'question',200),'answer':txt(item,'answer',4000)})
    clean.update(noticeEnabled=value['noticeEnabled'],faqs=cleaned)
    return write(c,user,'content',clean,data.get('revision'),h)

def sync_revision(c,user):
    import hashlib
    if user['role']=='admin':
        parts=[tuple(c.execute('SELECT COUNT(*),MAX(id) FROM audit').fetchone()),
               [tuple(r) for r in c.execute('SELECT id,last_seen/60 FROM supply_workers ORDER BY id')]]
    else:
        ident=user['id'];parts=[]
        queries=[
          ('SELECT COUNT(*),SUM(version),MAX(updated_at) FROM orders WHERE user_id=?',(ident,)),
          ('SELECT COUNT(*),SUM(updated_at) FROM tickets WHERE user_id=?',(ident,)),
          ('SELECT COUNT(*),MAX(m.id) FROM messages m JOIN tickets t ON t.id=m.ticket_id WHERE t.user_id=?',(ident,)),
          ('SELECT COUNT(*),MAX(id),SUM(delta) FROM wallet_ledger WHERE user_id=?',(ident,)),
          ('SELECT COUNT(*),SUM(a.version) FROM account_inventory a JOIN orders o ON o.id=a.order_id WHERE o.user_id=?',(ident,)),
          ('SELECT COUNT(*),SUM(revision) FROM client_licenses WHERE user_id=?',(ident,)),
          ('SELECT id,status FROM topups WHERE user_id=? ORDER BY id',(ident,)),
          ('SELECT id,status FROM withdrawals WHERE user_id=? ORDER BY id',(ident,))]
        for sql,args in queries:parts.append([tuple(r) for r in c.execute(sql,args)])
    parts.append([(r['key'],r['value']) for r in c.execute('SELECT * FROM settings ORDER BY key') if r['key'] in PUBLIC_SETTINGS or r['key'].startswith('storefront.')])
    return {'revision':hashlib.sha256(json.dumps(parts,ensure_ascii=False).encode()).hexdigest()}
