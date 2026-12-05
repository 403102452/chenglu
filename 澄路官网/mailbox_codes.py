"""Read only fresh, recipient-scoped verification mail over verified TLS IMAP."""
import imaplib,re,ssl,time
from email import policy
from email.parser import BytesParser
from email.utils import getaddresses
from html.parser import HTMLParser
from urllib.parse import urlsplit
class MailboxError(Exception):
    def __init__(self,message,status=503):super().__init__(message);self.status=status

# Explicit, product-bound profiles, never administrator-provided regular expressions.
SENDER_PROFILES={'anthropic-login-v1':('claude',re.compile(r'no-reply(?:-[a-z0-9_-]+)?@mail\.anthropic\.com',re.I))}

def sender_options(forwarded,product):
    profile=forwarded.get('sender_profiles',{}).get(product,'')
    if profile and (profile not in SENDER_PROFILES or SENDER_PROFILES[profile][0]!=product):
        raise MailboxError('官方发件规则与产品不匹配')
    return {'sender_profile':profile}

def gmail_folders(mail):
    """Discover localized special-use folders; All Mail excludes Gmail Spam."""
    try:status,rows=mail.list()
    except imaplib.IMAP4.error:return ['INBOX']
    all_mail=None;spam=None
    if status=='OK':
        for row in rows or []:
            if not isinstance(row,bytes):continue
            match=re.match(rb'^\(([^)]*)\)\s+"[^"]*"\s+(.+)$',row)
            if not match:continue
            if re.search(rb'\\All(?:\s|$)',match[1],re.I):all_mail=match[2].decode('ascii')
            if re.search(rb'\\(?:Junk|Spam)(?:\s|$)',match[1],re.I):spam=match[2].decode('ascii')
    return list(dict.fromkeys(['INBOX']+[x for x in (all_mail,spam) if x]))

class TextOnly(HTMLParser):
    def __init__(self):super().__init__();self.parts=[];self.skip=0
    def handle_starttag(self,tag,attrs):
        if tag in ('script','style'):self.skip+=1
    def handle_endtag(self,tag):
        if tag in ('script','style'):self.skip=max(0,self.skip-1)
    def handle_data(self,data):
        if not self.skip:self.parts.append(data)

def official_claude_link(value):
    try:
        u=urlsplit(value)
        return bool(len(value)<=2048 and u.scheme=='https' and u.hostname=='claude.ai' and not u.username and not u.password and u.port is None and u.path in ('/magic-link','/login','/auth/verify','/auth/callback') and (u.query or u.fragment) and not any(ch.isspace() for ch in value))
    except (ValueError,TypeError):return False

class LoginLinks(HTMLParser):
    def __init__(self):super().__init__();self.links=[];self.href=None;self.label=[]
    def handle_starttag(self,tag,attrs):
        if tag=='a':self.href=dict(attrs).get('href');self.label=[]
    def handle_data(self,data):
        if self.href:self.label.append(data)
    def handle_endtag(self,tag):
        if tag=='a':
            if self.href and official_claude_link(self.href) and re.search(r'sign[ -]?in|log[ -]?in|verify|登录|登入|验证',' '.join(self.label),re.I):self.links.append(self.href)
            self.href=None;self.label=[]

def extract_code(raw,recipient,senders,require_gmail_auth=False,allow_claude_links=False,sender_profile=''):
    if len(raw)>65536:return None
    msg=BytesParser(policy=policy.default).parsebytes(raw)
    sender=getaddresses(msg.get_all('From',[]))
    if len(sender)!=1:return None
    if sender_profile and (sender_profile not in SENDER_PROFILES or not require_gmail_auth):return None
    profile_matches=bool(sender_profile and SENDER_PROFILES[sender_profile][1].fullmatch(sender[0][1]))
    if not profile_matches and sender[0][1].lower() not in {s.lower() for s in senders}:return None
    if require_gmail_auth:
        auth=msg.get_all('Authentication-Results',[])
        if not auth or not re.match(r'^\s*mx\.google\.com\s*;',str(auth[0]),re.I):return None
        domain=sender[0][1].lower().rsplit('@',1)[-1]
        # Gmail's top authentication result must authenticate the exact sender domain.
        if not re.search(r'(?:dkim=pass\b[^;]*header\.(?:i=@|d=)|dmarc=pass\b[^;]*header\.from=)'+re.escape(domain)+r'(?=[\s;]|$)',str(auth[0]),re.I):return None
    recipients=getaddresses(msg.get_all('To',[])+msg.get_all('Delivered-To',[])+msg.get_all('X-Original-To',[]))
    if recipient.lower() not in {x[1].lower() for x in recipients}:return None
    pieces=[str(msg.get('Subject',''))];links=[]
    for part in msg.walk():
        if part.get_content_disposition()=='attachment' or part.get_content_type() not in ('text/plain','text/html'):continue
        try:body=part.get_content()
        except (LookupError,ValueError):continue
        if not isinstance(body,str):continue
        if part.get_content_type()=='text/html':
            link_parser=LoginLinks();link_parser.feed(body);links.extend(link_parser.links)
            parser=TextOnly();parser.feed(body);body=' '.join(parser.parts)
        elif allow_claude_links:links.extend(url for url in re.findall(r'https://[^\s<>"\)]+',body) if official_claude_link(url))
        pieces.append(body)
    content='\n'.join(pieces)
    # Do not surface password-reset, payment or unrelated mail as a login code.
    if re.search(r'reset.{0,25}password|password.{0,25}reset|重置密码|找回密码|payment|transaction|支付|转账',content,re.I):return None
    if not re.search(r'verification|verify|sign[ -]?in|log[ -]?in|one.time|验证码|登录|登入|confirm.{0,15}email',content,re.I):return None
    codes=set(re.findall(r'(?<![\w])\d{6}(?![\w])',content))
    if len(codes)==1:return next(iter(codes))
    if not codes and allow_claude_links and len(set(links))==1:return {'login_url':links[0]}
    return None

def verified_imap(host,address,password,timeout=10):
    """Shared verified TLS transport. Callers select folders read-only and use PEEK."""
    if host not in ('imap.migadu.com','imap.gmail.com'):raise MailboxError('不支持的只读收信服务')
    mail=imaplib.IMAP4_SSL(host,993,ssl_context=ssl.create_default_context(),timeout=timeout)
    try:mail.login(address,password)
    except Exception:
        try:mail.logout()
        except Exception:pass
        raise
    return mail

def read_email(address,password,senders,host="imap.migadu.com",at=None,login_address=None,since=None,allow_claude_links=False,sender_profile=''):
    at=int(time.time() if at is None else at)
    if host not in ('imap.migadu.com','imap.gmail.com'):raise MailboxError('当前取件仅支持 Migadu 或 Gmail TLS 邮箱')
    if not re.fullmatch(r'[a-zA-Z0-9._+%-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}',address):raise MailboxError('收件地址格式不正确')
    if sender_profile and (sender_profile not in SENDER_PROFILES or host!='imap.gmail.com'):raise MailboxError('官方发件规则仅支持 Gmail 验签收件')
    if not isinstance(senders,list) or not (senders or sender_profile) or any(not isinstance(s,str) or not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',s) for s in senders):raise MailboxError('请配置实际登录邮件的完整发件地址或已验证规则')
    mail=None;deadline=time.monotonic()+20
    try:
        mail=verified_imap(host,login_address or address,password)
        folders=gmail_folders(mail) if host=='imap.gmail.com' else ['INBOX']
        matches=[];queried=False
        for folder in folders:
            if time.monotonic()>deadline:break
            status,_=mail.select(folder,readonly=True)
            if status!='OK':continue
            status,items=mail.uid('search',None,'SINCE',time.strftime('%d-%b-%Y',time.gmtime(at-86400)),'OR','TO','"'+address+'"','OR','HEADER','X-Original-To','"'+address+'"','HEADER','Delivered-To','"'+address+'"')
            if status!='OK':continue
            queried=True
            for uid in list(reversed(items[0].split() if items and items[0] else []))[:20]:
                if time.monotonic()>deadline:break
                status,records=mail.uid('fetch',uid,'(INTERNALDATE RFC822.SIZE BODY.PEEK[]<0.65537>)')
                if status!='OK':continue
                for item in records:
                    if not isinstance(item,tuple) or len(item)!=2:continue
                    meta,raw=item
                    size=re.search(rb'RFC822.SIZE (\d+)',meta);stamp=imaplib.Internaldate2tuple(meta)
                    if not size or int(size[1])>65536 or not stamp:continue
                    received=int(time.mktime(stamp))
                    if not at-300<=received<=at+30:continue
                    if since is not None and received<int(since):continue
                    code=extract_code(raw,address,senders,require_gmail_auth=host=='imap.gmail.com',allow_claude_links=allow_claude_links,sender_profile=sender_profile)
                    if code:matches.append((received,code))
        if not queried:raise MailboxError('邮箱查询暂未完成',503)
        if matches:
            received,code=max(matches,key=lambda x:x[0])
            if isinstance(code,dict):return dict(code,code=None,kind='email_link',received_at=received,display_until=min(at+60,received+300),note='识别到 Claude 官方邮件登录链接，仅限当前账号；有效期以官方为准。')
            return {'code':code,'kind':'email','received_at':received,'display_until':min(at+60,received+300),'note':'仅显示最近五分钟内的登录邮件；实际有效期以平台为准。'}
        return {'code':None,'kind':'email','note':'尚未收到可识别的新登录验证码，可稍后重新读取。'}
    except (imaplib.IMAP4.error,OSError,ValueError):raise MailboxError('邮箱连接或身份验证未通过，请联系管理员核对邮箱配置',503)
    finally:
        if mail:
            try:mail.logout()
            except Exception:pass
