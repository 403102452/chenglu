"""Server-local integration configuration. Never return secret values over HTTP."""
import json,os,re
from pathlib import Path
ROOT=Path(__file__).resolve().parent
class ConfigError(Exception):pass

def load():
    path=Path(os.environ.get('CHENGLU_INTEGRATIONS',ROOT/'integrations.local.json'))
    if not path.is_file():return {}
    try:
        value=json.loads(path.read_text())
        if not isinstance(value,dict):raise ValueError()
        return value
    except (ValueError,OSError):raise ConfigError('接入配置文件无法读取，请核对 JSON 格式')

def secret(path):
    if not isinstance(path,str) or not path:raise ConfigError('未配置密钥文件')
    target=Path(path).expanduser()
    if not target.is_absolute():target=ROOT/target
    if not target.is_file():raise ConfigError('密钥文件不存在')
    if target.stat().st_mode & 0o077:raise ConfigError('密钥文件权限过宽，请设置 chmod 600')
    return target.read_text().strip()

FIELDS={
 'mail':['domain','user','api_key_file','recovery_email'],
 'wechat':['appid','mchid','merchant_serial','private_key_file','platform_public_key_id','platform_public_key_file','api_v3_key_file'],
 'alipay':['app_id','seller_id','private_key_file','public_key_file']}

def sender_products(forwarded):
    from mailbox_codes import SENDER_PROFILES
    senders=forwarded.get('allowed_senders',{})
    if not isinstance(senders,dict):return []
    profiles=forwarded.get('sender_profiles',{})
    if not isinstance(profiles,dict):return []
    out=[]
    for product in ('claude','gpt','antigravity','muse'):
        profile=profiles.get(product,'')
        if not isinstance(profile,str) or (profile and SENDER_PROFILES.get(profile,('',None))[0]!=product):continue
        addresses=senders.get(product,[])
        if isinstance(addresses,list) and (addresses or profile) and all(isinstance(s,str) and re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',s) for s in addresses):out.append(product)
    return out

def readiness(config=None):
    config=load() if config is None else config;out={}
    for service,keys in FIELDS.items():
        section=config.get(service,{})
        if service=='mail' and section.get('provider')=='cloudflare':keys=['domain','zone_id','api_key_file','forward_to']
        missing=[k for k in keys if not section.get(k)]
        for key in keys:
            if key.endswith('_file') and section.get(key):
                try:secret(section[key])
                except (ConfigError,OSError):missing.append(key+'（文件或权限）')
        if service!='mail':
            base=config.get('public_base_url','')
            if not base.startswith('https://') or '?' in base or '#' in base:missing.append('public_base_url（HTTPS）')
        out[service]={'configured':not missing,'enabled':bool(section.get('enabled',service=='mail')),'missing':missing}
        if service=='mail':out[service].update(provider=section.get('provider',''),domain=section.get('domain',''),forward_to=section.get('forward_to',''))
    import email_auth
    out['auth_mail']=email_auth.readiness(config)
    pickup=config.get('pickup',{});forwarded=pickup.get('forwarded',{})
    missing=[]
    if config.get('mail',{}).get('provider')=='cloudflare':
        for k in ('domain','login_address','password_file'):
            if not forwarded.get(k):missing.append(k)
        if not sender_products(forwarded):missing.append('allowed_senders（配置完整官方发件地址或已验证的 sender_profiles 规则）')
        if forwarded.get('password_file'):
            try:
                if not secret(forwarded['password_file']):missing.append('password_file（空文件）')
            except (ConfigError,OSError):missing.append('password_file（文件或权限）')
        if pickup.get('imap_host')!='imap.gmail.com':missing.append('imap_host（Gmail）')
        mail=config.get('mail',{})
        if forwarded.get('domain')!=mail.get('domain') or forwarded.get('login_address','').lower()!=mail.get('forward_to','').lower():missing.append('转发域名或目标不一致')
    else:
        if not pickup.get('accounts'):missing.append('accounts')
    out['pickup']={'configured':not missing,'enabled':not missing,'missing':missing,'sender_products':sender_products(forwarded),'customer_login_enabled':pickup.get('customer_login_enabled') is True}
    return out
