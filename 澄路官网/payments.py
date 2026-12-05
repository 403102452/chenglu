"""WeChat Native / Alipay precreate adapters, verified callbacks and wallet settlement."""
import base64,datetime,hashlib,io,json,secrets,time,urllib.request,urllib.error
from decimal import Decimal,InvalidOperation
from urllib.parse import parse_qsl,quote,urlparse
import integration_config as cfg
from operations import OpsError,amount,txt,ledger,receipt

class PaymentError(OpsError):pass
ALIPAY_QR_TTL=15*60
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):return None

def crypto():
    from cryptography.hazmat.primitives import hashes,serialization
    from cryptography.hazmat.primitives.asymmetric import padding
    return hashes,serialization,padding

def verify_rsa(public_pem,data,signature):
    hashes,serialization,padding=crypto()
    try:serialization.load_pem_public_key(public_pem.encode()).verify(base64.b64decode(signature,validate=True),data,padding.PKCS1v15(),hashes.SHA256())
    except Exception:raise PaymentError('支付签名校验失败',400) from None

def cents(value):
    try:
        n=Decimal(str(value))*100
        if not n.is_finite() or n!=n.to_integral_value() or n<0:raise ValueError()
        return int(n)
    except (InvalidOperation,ValueError):raise PaymentError('支付金额格式不正确')

class Wechat:
    def __init__(self,settings,base):self.s=settings;self.base=base
    def verify(self,headers,raw):
        h={k.lower():v for k,v in headers.items()}
        if h.get('wechatpay-serial')!=self.s['platform_public_key_id']:raise PaymentError('微信支付公钥标识不匹配')
        try:
            ts=h['wechatpay-timestamp'];nonce=h['wechatpay-nonce'];signature=h['wechatpay-signature']
            if abs(int(ts)-int(time.time()))>300:raise ValueError()
        except (KeyError,ValueError):raise PaymentError('微信通知缺少签名或时间无效')
        verify_rsa(cfg.secret(self.s['platform_public_key_file']),(ts+'\n'+nonce+'\n').encode()+raw+b'\n',signature)
    def request(self,method,path,body=None):
        hashes,serialization,padding=crypto();stamp=str(int(time.time()));nonce=secrets.token_hex(16)
        raw=json.dumps(body,ensure_ascii=False,separators=(',',':')).encode() if body is not None else b''
        key=serialization.load_pem_private_key(cfg.secret(self.s['private_key_file']).encode(),password=None)
        message=(method+'\n'+path+'\n'+stamp+'\n'+nonce+'\n').encode()+raw+b'\n'
        signature=base64.b64encode(key.sign(message,padding.PKCS1v15(),hashes.SHA256())).decode()
        auth='WECHATPAY2-SHA256-RSA2048 '+','.join(f'{k}="{v}"' for k,v in {'mchid':self.s['mchid'],'nonce_str':nonce,'timestamp':stamp,'serial_no':self.s['merchant_serial'],'signature':signature}.items())
        request=urllib.request.Request('https://api.mch.weixin.qq.com'+path,data=raw if method!='GET' else None,method=method,headers={'Authorization':auth,'Accept':'application/json','Content-Type':'application/json'})
        try:
            with urllib.request.build_opener(NoRedirect()).open(request,timeout=20) as response:
                payload=response.read(131073)
                if len(payload)>131072:raise PaymentError('支付返回数据过大')
                self.verify(response.headers,payload);return json.loads(payload)
        except (urllib.error.URLError,TimeoutError,ValueError):raise PaymentError('微信支付请求未确认成功，请查询状态，勿重复付款',502) from None
    def create(self,row):
        r=self.request('POST','/v3/pay/transactions/native',{'appid':self.s['appid'],'mchid':self.s['mchid'],'description':'澄路账户充值','out_trade_no':row['id'],'notify_url':self.base+'/api/payments/notify/wechat','amount':{'total':row['amount_cents'],'currency':'CNY'}})
        code=r.get('code_url','')
        if not code.startswith('weixin://wxpay/'):raise PaymentError('微信未返回有效支付二维码')
        return code
    def normalize(self,r):
        if r.get('appid')!=self.s['appid'] or r.get('mchid')!=self.s['mchid']:raise PaymentError('收款商户不匹配')
        if r.get('amount',{}).get('currency')!='CNY':raise PaymentError('支付币种不匹配')
        total=r['amount'].get('total')
        if type(total) is not int:raise PaymentError('支付金额格式错误')
        return {'id':r.get('out_trade_no'),'reference':r.get('transaction_id'),'amount_cents':total,'paid':r.get('trade_state')=='SUCCESS'}
    def query(self,row):return self.normalize(self.request('GET','/v3/pay/transactions/out-trade-no/'+quote(row['id'],safe='')+'?mchid='+quote(self.s['mchid'],safe='')))
    def notification(self,headers,raw):
        self.verify(headers,raw)
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        from cryptography.exceptions import InvalidTag
        try:
            event=json.loads(raw);resource=event['resource']
            if resource.get('algorithm')!='AEAD_AES_256_GCM':raise ValueError()
            data=AESGCM(cfg.secret(self.s['api_v3_key_file']).encode()).decrypt(resource['nonce'].encode(),base64.b64decode(resource['ciphertext'],validate=True),resource.get('associated_data','').encode())
            r=self.normalize(json.loads(data))
            if event.get('event_type')!='TRANSACTION.SUCCESS':r['paid']=False
            return r
        except (ValueError,KeyError,TypeError,InvalidTag):raise PaymentError('微信通知解密失败') from None

class Alipay:
    def __init__(self,settings,base):self.s=settings;self.base=base
    def request(self,method,body):
        from alipay.aop.api.AlipayClientConfig import AlipayClientConfig
        from alipay.aop.api.DefaultAlipayClient import DefaultAlipayClient
        from alipay.aop.api.request.AlipayTradePrecreateRequest import AlipayTradePrecreateRequest
        from alipay.aop.api.request.AlipayTradeQueryRequest import AlipayTradeQueryRequest
        hashes,serialization,padding=crypto()
        conf=AlipayClientConfig(sandbox_debug=bool(self.s.get('sandbox')));conf.app_id=self.s['app_id'];conf.timeout=20
        key=serialization.load_pem_private_key(cfg.secret(self.s['private_key_file']).encode(),password=None)
        conf.app_private_key=key.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.TraditionalOpenSSL,serialization.NoEncryption()).decode()
        conf.alipay_public_key=cfg.secret(self.s['public_key_file'])
        request=AlipayTradePrecreateRequest() if method=='create' else AlipayTradeQueryRequest();request.biz_content=body
        if method=='create':request.notify_url=self.base+'/api/payments/notify/alipay'
        try:r=json.loads(DefaultAlipayClient(alipay_client_config=conf).execute(request))
        except Exception:raise PaymentError('支付宝请求未确认成功，请查询状态，勿重复付款',502) from None
        if method=='query' and r.get('code')=='40004' and r.get('sub_code')=='ACQ.TRADE_NOT_EXIST':return r
        if r.get('code')!='10000':raise PaymentError('支付宝未确认请求，请在商户平台核对',502)
        return r
    def create(self,row):
        r=self.request('create',{'out_trade_no':row['id'],'seller_id':self.s['seller_id'],'total_amount':format(Decimal(row['amount_cents'])/100,'.2f'),'subject':'澄路账户充值','timeout_express':'15m','qr_code_timeout_express':'15m'})
        if r.get('out_trade_no')!=row['id']:raise PaymentError('支付宝返回订单号不匹配',409)
        code=r.get('qr_code','')
        if urlparse(code).scheme!='https' or urlparse(code).hostname!='qr.alipay.com':raise PaymentError('支付宝未返回有效支付二维码')
        return code
    def normalize(self,r):
        return {'id':r.get('out_trade_no'),'reference':r.get('trade_no'),'amount_cents':cents(r.get('total_amount')),'paid':r.get('trade_status') in ('TRADE_SUCCESS','TRADE_FINISHED'),'closed':r.get('trade_status')=='TRADE_CLOSED'}
    def query(self,row):
        r=self.request('query',{'out_trade_no':row['id']})
        # Precreated QR orders may not become queryable until the buyer scans.
        if r.get('code')=='40004' and r.get('sub_code')=='ACQ.TRADE_NOT_EXIST':
            return {'id':row['id'],'amount_cents':row['amount_cents'],'paid':False}
        # Query responses need not include seller_id. The signed application request,
        # saved merchant scope, order id and amount bind the result to this payment.
        if 'seller_id' in r and r['seller_id']!=self.s['seller_id']:raise PaymentError('支付宝收款主体不匹配')
        return self.normalize(r)
    def notification(self,headers,raw):
        try:
            pairs=parse_qsl(raw.decode('utf-8'),keep_blank_values=True,strict_parsing=True,max_num_fields=150)
            r=dict(pairs)
            if len(r)!=len(pairs) or r.get('sign_type')!='RSA2':raise ValueError()
            message='&'.join(k+'='+v for k,v in sorted(r.items()) if k not in ('sign','sign_type') and v)
            verify_rsa(cfg.secret(self.s['public_key_file']),message.encode(),r.get('sign',''))
            if r.get('app_id')!=self.s['app_id'] or r.get('seller_id')!=self.s['seller_id']:raise PaymentError('支付宝收款主体不匹配')
            return self.normalize(r)
        except (UnicodeError,ValueError):raise PaymentError('支付宝通知格式错误') from None

def provider(name):
    config=cfg.load();section=config.get(name,{})
    if name not in ('wechat','alipay') or not section.get('enabled'):raise PaymentError('此支付渠道尚未开启',409)
    ready=cfg.readiness(config)[name]
    if not ready['configured']:raise PaymentError('支付渠道配置不完整，请联系商家',503)
    if name=='alipay' and section.get('sandbox') and not __import__('os').environ.get('CHENGLU_PAYMENT_TEST_MODE'):raise PaymentError('沙箱只能在隔离测试环境启用',503)
    base=config['public_base_url'].rstrip('/')
    return (Wechat if name=='wechat' else Alipay)(section,base)

def merchant_scope(p):
    return hashlib.sha256(json.dumps(p.s,sort_keys=True).encode()).hexdigest()

def initialize(c):
    c.execute('CREATE TABLE IF NOT EXISTS payment_intents(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),provider TEXT NOT NULL,amount_cents INTEGER NOT NULL,request_key TEXT NOT NULL,status TEXT NOT NULL,code_url TEXT NOT NULL DEFAULT "",provider_reference TEXT NOT NULL DEFAULT "",merchant_scope TEXT NOT NULL,created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL,UNIQUE(user_id,request_key))')

def public(row):
    out={k:row[k] for k in ('id','provider','amount_cents','status','created_at','updated_at')}
    out['server_time']=int(time.time())
    out['expires_at']=row['created_at']+ALIPAY_QR_TTL if row['provider']=='alipay' else None
    out['qr_expired']=bool(out['expires_at'] and out['server_time']>=out['expires_at'])
    return out

def settle(c,name,event,p):
    row=c.execute('SELECT * FROM payment_intents WHERE id=?',(event.get('id'),)).fetchone()
    if not row or row['provider']!=name:raise PaymentError('支付单不存在',404)
    if row['merchant_scope']!=merchant_scope(p):raise PaymentError('商户配置已变化，请人工核对该支付单',409)
    if type(event.get('amount_cents')) is not int or event['amount_cents']!=row['amount_cents']:raise PaymentError('实付金额与充值单不符',409)
    if not event.get('paid'):
        if event.get('closed') and row['status']!='paid':
            c.execute("UPDATE payment_intents SET status='closed',updated_at=? WHERE id=?",(int(time.time()),row['id']))
            row=c.execute('SELECT * FROM payment_intents WHERE id=?',(row['id'],)).fetchone()
        return public(row)
    reference=event.get('reference')
    if not isinstance(reference,str) or not 1<=len(reference)<=128:raise PaymentError('缺少支付渠道交易号')
    if row['status']=='paid':
        if row['provider_reference']!=reference:raise PaymentError('支付交易号冲突',409)
        return public(row)
    receipt(c,reference,'online_topup',row['id'])
    ledger(c,row['user_id'],row['amount_cents'],'topup',row['id'])
    c.execute("UPDATE payment_intents SET status='paid',provider_reference=?,updated_at=? WHERE id=?",(reference,int(time.time()),row['id']))
    c.execute('INSERT INTO audit(actor_id,action,target,created_at) VALUES(?,?,?,?)',(None,'payment_'+name+'_credited',row['id'],int(time.time())))
    return public(c.execute('SELECT * FROM payment_intents WHERE id=?',(row['id'],)).fetchone())

def start(connection,user,d,h):
    name=txt(d,'provider',20);n=amount(d);key=txt(d,'request_key',80);p=provider(name)
    with connection() as c:
        c.execute('BEGIN IMMEDIATE');h.limit(c,'online_topup:'+user['id'],20,3600)
        old=c.execute('SELECT * FROM payment_intents WHERE user_id=? AND request_key=?',(user['id'],key)).fetchone()
        if old:
            if old['provider']!=name or old['amount_cents']!=n:raise PaymentError('重复请求内容不一致',409)
            return public(old)
        ident='P'+secrets.token_hex(12);stamp=int(time.time())
        c.execute('INSERT INTO payment_intents(id,user_id,provider,amount_cents,request_key,status,merchant_scope,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)',(ident,user['id'],name,n,key,'creating',merchant_scope(p),stamp,stamp))
        row=dict(c.execute('SELECT * FROM payment_intents WHERE id=?',(ident,)).fetchone())
    try:
        code=p.create(row)
        with connection() as c:c.execute("UPDATE payment_intents SET code_url=?,status=CASE WHEN status='paid' THEN status ELSE 'pending' END,updated_at=? WHERE id=?",(code,int(time.time()),ident))
    except Exception:
        with connection() as c:c.execute("UPDATE payment_intents SET status='unknown',updated_at=? WHERE id=? AND status='creating'",(int(time.time()),ident))
        # Preserve the same identifier for reconciliation; never silently create a second charge.
    with connection() as c:return public(c.execute('SELECT * FROM payment_intents WHERE id=?',(ident,)).fetchone())

def check(connection,user,ident,h):
    with connection() as c:
        h.limit(c,'payment_query:'+user['id'],20,60)
        row=c.execute('SELECT * FROM payment_intents WHERE id=? AND user_id=?',(ident,user['id'])).fetchone()
        if not row:raise PaymentError('充值单不存在',404)
        row=dict(row)
    if row['status']=='paid':return public(row)
    p=provider(row['provider'])
    if row['merchant_scope']!=merchant_scope(p):raise PaymentError('商户配置已变化，请联系商家核对',409)
    event=p.query(row)
    if event.get('id')!=ident:raise PaymentError('渠道返回订单号不匹配',409)
    with connection() as c:
        c.execute('BEGIN IMMEDIATE');return settle(c,row['provider'],event,p)

def qr_png(row):
    if row['status']!='pending' or not row['code_url']:raise PaymentError('此订单暂时没有可用二维码',409)
    if public(row)['qr_expired']:raise PaymentError('二维码展示已到期，请先查询原订单付款结果',409)
    import qrcode
    image=qrcode.make(row['code_url']);buffer=io.BytesIO();image.save(buffer,format='PNG');return buffer.getvalue()
