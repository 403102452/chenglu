"""Bounded read-only login-mail adapter. Never return message bodies or credentials."""
import hashlib,html,imaplib,re,ssl,time
from email import policy
from email.parser import BytesParser
from email.utils import getaddresses
from html.parser import HTMLParser
from urllib.parse import urlsplit,unquote
from mailbox_codes import MailboxError,verified_imap,sender_options,SENDER_PROFILES
import integration_config as config

MAX_BYTES=128*1024

def allows_link(value,kind=None):
    if not isinstance(value,str) or len(value)>4096 or any(ord(x)<33 or ord(x)==127 for x in value):return False
    try:
        decoded=unquote(value)
        if any(ord(x)<32 or ord(x)==127 for x in decoded) or '\\' in decoded:return False
        u=urlsplit(value)
        if u.scheme!='https' or u.netloc!='claude.ai' or u.hostname!='claude.ai' or u.port is not None or u.username or u.password:return False
        prefixes=('/join',) if kind=='invite' else ('/magic-link',) if kind=='login' else ('/magic-link','/join')
        return any(u.path==p or u.path.startswith(p+'/') for p in prefixes) and not any(x in ('.','..') for x in unquote(u.path).split('/'))
    except (ValueError,TypeError):return False

class Links(HTMLParser):
    def __init__(self):super().__init__();self.links=[]
    def handle_starttag(self,tag,attrs):
        if tag=='a':self.links.extend(v for k,v in attrs if k=='href' and v)

def extract(raw,recipient,senders,kind,forwarded_to=None,sender_profile=''):
    if len(raw)>MAX_BYTES:return None
    msg=BytesParser(policy=policy.default).parsebytes(raw)
    sender=getaddresses(msg.get_all('From',[]))
    if len(sender)!=1:return None
    profile=SENDER_PROFILES.get(sender_profile)
    profile_matches=bool(forwarded_to and profile and profile[0]=='claude' and profile[1].fullmatch(sender[0][1]))
    if sender[0][1].lower() not in {s.lower() for s in senders} and not profile_matches:return None
    if forwarded_to:
        auth=msg.get_all('Authentication-Results',[])
        if not auth or not re.match(r'^\s*mx\.google\.com\s*;',str(auth[0]),re.I):return None
        domain=sender[0][1].lower().rsplit('@',1)[-1]
        if not re.search(r'(?:dkim=pass\b[^;]*header\.(?:i=@|d=)|dmarc=pass\b[^;]*header\.from=)'+re.escape(domain)+r'(?=[\s;]|$)',str(auth[0]),re.I):return None
        # A shared inbox's Delivered-To is not proof of the original customer.
        recipients={a.lower() for _,a in getaddresses(sum((msg.get_all(h,[]) for h in ('To','Cc','Bcc','X-Original-To')),[])) if a}
        delivered={a.lower() for _,a in getaddresses(msg.get_all('Delivered-To',[])) if a}
        if recipients!={recipient.lower()} or not delivered.issubset({recipient.lower(),forwarded_to.lower()}):return None
    else:
        recipients={a.lower() for _,a in getaddresses(msg.get_all('To',[])+msg.get_all('Delivered-To',[])+msg.get_all('X-Original-To',[])) if a}
        if recipients!={recipient.lower()}:return None
    ids=msg.get_all('Message-ID',[])
    if len(ids)!=1 or not re.fullmatch(r'<[^\s<>]{1,900}>',str(ids[0])):return None
    links=[];texts=[str(msg.get('Subject',''))]
    for part in msg.walk():
        if part.get_content_disposition()=='attachment' or part.get_content_type() not in ('text/plain','text/html'):continue
        try:body=part.get_content()
        except (LookupError,ValueError):continue
        if not isinstance(body,str):continue
        texts.append(body)
        if part.get_content_type()=='text/html':
            parser=Links();parser.feed(body);links.extend(parser.links)
        else:links.extend(html.unescape(x) for x in re.findall(r'https://[^\s<>"\)]+',body))
    content='\n'.join(texts)
    if re.search(r'reset.{0,25}password|password.{0,25}reset|重置密码|payment|transaction|支付|转账',content,re.I):return None
    valid={x for x in links if allows_link(x,kind)}
    if len(valid)!=1:return None
    return {'url':valid.pop(),'messageDigest':hashlib.sha256((recipient.lower()+'\n'+str(ids[0])).encode()).hexdigest()}

def read_login_mail(account,created_at,kind,consumed=(),at=None):
    """Use the configured shared Gmail reader, or legacy per-account Migadu."""
    stamp=int(time.time() if at is None else at);cfg=config.load();p=cfg.get('pickup',{})
    if p.get('imap_host')=='imap.gmail.com' or cfg.get('mail',{}).get('provider')=='cloudflare':
        return read_forwarded_login(account,created_at,kind,consumed,stamp)
    settings=p.get('accounts',{}).get(account['id'],{})
    senders=settings.get('allowed_senders',[])
    if p.get('imap_host','imap.migadu.com')!='imap.migadu.com' or not isinstance(senders,list) or not senders or any(not isinstance(x,str) or not re.fullmatch(r'[^\s@]+@(?:mail\.)?anthropic\.com',x,re.I) for x in senders):raise MailboxError('请配置 Migadu TLS 收信及准确的 Anthropic 官方发件地址')
    address=account['email']
    if not re.fullmatch(r'[A-Za-z0-9._+%-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}',address):raise MailboxError('库存邮箱地址无效')
    try:password=config.secret(settings.get('imap_password_file',''))
    except (config.ConfigError,OSError):raise MailboxError('登录邮箱尚未配置，请联系管理员')
    mail=None;matches=[];deadline=time.monotonic()+12
    try:
        mail=verified_imap('imap.migadu.com',address,password,timeout=4)
        status,_=mail.select('INBOX',readonly=True)
        if status!='OK':raise MailboxError('登录邮箱暂不可用')
        status,items=mail.uid('search',None,'SINCE',time.strftime('%d-%b-%Y',time.gmtime(created_at-5)),'TO','"'+address+'"')
        if status!='OK':raise MailboxError('登录邮箱查询暂不可用')
        for uid in list(reversed(items[0].split() if items and items[0] else []))[:15]:
            if time.monotonic()>deadline:break
            status,records=mail.uid('fetch',uid,'(INTERNALDATE RFC822.SIZE BODY.PEEK[]<0.131073>)')
            if status!='OK':continue
            for item in records or []:
                if not isinstance(item,tuple) or len(item)!=2:continue
                meta,raw=item;size=re.search(rb'RFC822.SIZE (\d+)',meta);received=imaplib.Internaldate2tuple(meta)
                if not size or int(size[1])>MAX_BYTES or not received:continue
                received=int(time.mktime(received))
                if not created_at-5<=received<=stamp+5:continue
                result=extract(raw,address,senders,kind)
                if result and result['messageDigest'] not in consumed:matches.append((received,result))
        return max(matches,key=lambda x:x[0])[1] if matches else None
    except (imaplib.IMAP4.error,OSError,ValueError):raise MailboxError('登录邮箱查询未完成，请稍后重试')
    finally:
        if mail:
            try:mail.logout()
            except Exception:pass

def read_forwarded_login(account,created_at,kind,consumed,stamp):
    # Reuse the same domain, destination, enabled flag and sender-authentication
    # checks as the website handoff. A forwarded address is not a Gmail login.
    from customer_login_mail import settings
    from client_forwarded_mail import read_links
    if kind not in ('login','invite'):raise MailboxError('不支持的官方邮件类型')
    forwarded,password,fingerprint=settings(account)
    senders=forwarded.get('allowed_senders',{}).get('claude',[])
    profile=sender_options(forwarded,'claude')['sender_profile']
    if not isinstance(senders,list) or not (senders or profile) or any(not isinstance(s,str) or not re.fullmatch(r'[^\s@]+@(?:mail\.)?anthropic\.com',s,re.I) for s in senders):raise MailboxError('请配置 Anthropic 官方发件地址或已验证的官方发件规则')
    result=read_links(account['email'],forwarded['login_address'],password,senders,profile,created_at,kind,consumed,stamp,extract)
    if settings(account)[2]!=fingerprint:raise MailboxError('邮件配置已变化，请重新发起登录')
    return result
