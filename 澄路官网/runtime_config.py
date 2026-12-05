"""Production startup checks; no network calls or secret values in errors."""
import os,re,stat
from pathlib import Path

class RuntimeConfigError(Exception):pass

def domain(value):
    if not isinstance(value,str) or len(value)>253 or not re.fullmatch(r'(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}',value):
        raise RuntimeConfigError('请使用不含协议、路径或端口的公网域名')
    if value.endswith(('.localhost','.local','.test','.invalid')):raise RuntimeConfigError('生产环境不能使用本地域名或测试域名')
    return value

def validate(env=None):
    env=os.environ if env is None else env
    if env.get('CHENGLU_INGRESS_CONFIG'):
        import ingress_authority
        try:ingress_authority.configuration(env)
        except ingress_authority.OpsError:raise RuntimeConfigError('私有入口执行器配置无效')
    if env.get('CHENGLU_PRODUCTION')!='1':return
    if env.get('CHENGLU_SECURE_COOKIE')!='1':raise RuntimeConfigError('生产环境必须启用 Secure Cookie，并通过 HTTPS 反向代理访问')
    hosts=env.get('CHENGLU_ALLOWED_HOSTS','').split(',')
    if not hosts or any(not x.strip() for x in hosts):raise RuntimeConfigError('生产环境必须配置准确的公网 Host')
    for host in hosts:domain(host.strip().removesuffix(':443'))
    for key in ('CHENGLU_DATA_DIR','CHENGLU_INTEGRATIONS'):
        if not env.get(key) or not Path(env[key]).is_absolute():raise RuntimeConfigError(key+' 必须配置为绝对路径')
    file=Path(env['CHENGLU_INTEGRATIONS'])
    try:
        info=file.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_mode&0o077:raise RuntimeConfigError('接入配置必须为权限 0600 的常规文件')
    except OSError:raise RuntimeConfigError('生产接入配置文件不存在或不可读取')


def client_portal_origin(host):
    """Host has already passed Handler.origin_check; never accept paths or credentials."""
    if re.fullmatch(r'(?:127\.0\.0\.1|localhost):[0-9]{1,5}',host) and os.environ.get('CHENGLU_PRODUCTION')!='1':return 'http://'+host
    domain(host.removesuffix(':443'))
    return 'https://'+host
