"""Server-owned catalogue pricing; checkout creates a reviewable, unpaid order."""
import hashlib,json,time,secrets
from pathlib import Path
import storefront_admin,service_lifecycle
CATALOG=Path(__file__).parent/'dist'/'catalog.json'
class CheckoutError(Exception):
    def __init__(self,message,code=400):self.message=message;self.code=code

def initialize(c):
    c.execute('CREATE TABLE IF NOT EXISTS checkout_requests(user_id TEXT NOT NULL,request_key TEXT NOT NULL,fingerprint TEXT NOT NULL,order_id TEXT NOT NULL,PRIMARY KEY(user_id,request_key))')
    for row in [('software','澄路软件','澄路','桌面客户端永久授权','软件'),('kyc','KYC 服务','澄路','身份验证协助，服务方式待确认','服务'),('difference','补差价','澄路','按客服确认金额补差价','服务')]:
        c.execute('INSERT OR IGNORE INTO products(id,name,brand,description,tag) VALUES(?,?,?,?,?)',row)

def checkout(c,user,data,h):
    h.limit(c,'checkout:'+user['id'],30,3600)
    def text(key,limit,required=False):
        value=data.get(key,'')
        if not isinstance(value,str) or len(value)>limit:raise CheckoutError('输入内容无效')
        value=value.strip()
        if required and not value:raise CheckoutError('请填写 '+key)
        return value
    key=text('request_key',80,True);sku=text('sku',80,True);notes=text('notes',1000);origin=text('renewal_of',50)
    quantity=data.get('quantity',1)
    if type(quantity) is not int or not 1<=quantity<=10000:raise CheckoutError('份数必须为 1 至 10000 的整数')
    fingerprint=hashlib.sha256(json.dumps([sku,quantity,notes,origin],ensure_ascii=False).encode()).hexdigest()
    previous=c.execute('SELECT * FROM checkout_requests WHERE user_id=? AND request_key=?',(user['id'],key)).fetchone()
    if previous:
        if previous['fingerprint']!=fingerprint:raise CheckoutError('同一请求键的内容不同',409)
        return {'id':previous['order_id']}
    catalog=storefront_admin.catalog(c,True);
    if 'catalog_revision' in data and (type(data['catalog_revision']) is not int or data['catalog_revision']!=catalog['revision']):raise CheckoutError('商品方案已更新，请重新打开购买窗口确认价格',409)
    found=[(g,v) for g in catalog['items'] for v in g['variants'] if v['id']==sku]
    if not found:raise CheckoutError('套餐不存在',404)
    g,v=found[0]
    if not v['available'] or v['price_cents'] is None:raise CheckoutError('此套餐暂未开放下单',409)
    if quantity!=1 and g['id']!='difference':raise CheckoutError('此套餐一次只能购买一份')
    if not c.execute('SELECT 1 FROM products WHERE id=? AND active=1',(g['product_id'],)).fetchone():raise CheckoutError('此产品已下架',409)
    if g['id']=='renew':
        old=c.execute('SELECT * FROM orders WHERE id=? AND user_id=?',(origin,user['id'])).fetchone()
        if not old or old['status'] not in ('delivered','completed'):raise CheckoutError('请选择本人已交付的全套订单',409)
        if any(part['state']!='active' for part in service_lifecycle.components(c,old['id'])):raise CheckoutError('原订单有停用或退款权益，请先联系售后核对续费方案',409)
        old_products=json.loads(old['products'])
        if any(p.get('sku','').startswith('renew-') for p in old_products):
            old=c.execute('SELECT * FROM orders WHERE id=? AND user_id=?',(old['renewal_of'],user['id'])).fetchone()
            if not old or old['status'] not in ('delivered','completed'):raise CheckoutError('续费对应的原套餐已失效',409)
            if any(part['state']!='active' for part in service_lifecycle.components(c,old['id'])):raise CheckoutError('原套餐有停用或退款权益，请先联系售后核对续费方案',409)
            old_products=json.loads(old['products']);origin=old['id']
        tier='bundle-pro' if sku.startswith('renew-pro-') else 'bundle-max'
        if not any(p.get('sku')==tier for p in old_products):raise CheckoutError('续费档位须与原全套套餐一致',409)
    elif origin:raise CheckoutError('当前套餐不接受原订单关联')
    amount=v['price_cents']*quantity;t=int(time.time());ident='CL'+secrets.token_hex(8)
    product={'id':g['product_id'],'name':g['name']+' · '+v['label'],'sku':sku,'quantity':quantity,'unit_price_cents':v['price_cents']}
    plan=f"{product['name']}\n数量：{quantity}\n金额：¥{amount/100:.2f}\n{g['description']}\n价格核对日期：{catalog['checked_on']}\n库存、实际交付时间和售后条件待商家确认；确认完整方案后再付款。"
    c.execute('INSERT INTO orders(id,user_id,products,notes,status,amount_cents,plan,renewal_of,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?)',(ident,user['id'],json.dumps([product],ensure_ascii=False),notes,'pending_review',amount,plan,origin or None,t,t))
    c.execute('INSERT INTO checkout_requests VALUES(?,?,?,?)',(user['id'],key,fingerprint,ident))
    h.event(c,user,ident,'created','客户选择套餐提交订单，金额由服务端商品目录计算；未扣款')
    return {'id':ident}
