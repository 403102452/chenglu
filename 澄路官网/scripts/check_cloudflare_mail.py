#!/usr/bin/env python3
"""Configure existing Cloudflare/Gmail access locally; inspect routing without DNS writes."""
import argparse,getpass,json,os,sys,tempfile,imaplib,ssl
from pathlib import Path
from urllib.parse import urlencode
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import integration_config as config
from cloudflare_mail import Cloudflare,RoutingError

def private_write(path,text):
    path=Path(path);path.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
    fd,tmp=tempfile.mkstemp(prefix='.mail-config-',dir=path.parent)
    try:
        with os.fdopen(fd,'w') as f:f.write(text);f.flush();os.fsync(f.fileno())
        os.replace(tmp,path);path.chmod(0o600)
    finally:
        if Path(tmp).exists():Path(tmp).unlink()

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--save-cloudflare-token',action='store_true',help='通过不回显提示保存已创建的只读令牌')
    p.add_argument('--save-gmail-app-password',action='store_true',help='通过不回显提示保存已创建的 Gmail 应用专用密码')
    p.add_argument('--discover-zone',action='store_true',help='查询确切域名并保存 Zone ID')
    p.add_argument('--check',action='store_true',help='只读检查路由及 Gmail 身份验证；不发送邮件')
    args=p.parse_args();cfg=config.load();mail=cfg.get('mail',{});forwarded=cfg.get('pickup',{}).get('forwarded',{})
    if mail.get('provider')!='cloudflare':p.error('当前未选择 Cloudflare')
    for enabled,field,label in [(args.save_cloudflare_token,mail.get('api_key_file'),'Cloudflare 只读令牌'),(args.save_gmail_app_password,forwarded.get('password_file'),'Gmail 应用专用密码')]:
        if not enabled:continue
        if not field:p.error('尚未配置密钥保存路径')
        value=getpass.getpass(label+'（不回显）：').strip()
        if not value:p.error('输入为空，未保存')
        if label.startswith('Gmail'):value=value.replace(' ','')
        path=Path(field);private_write(path if path.is_absolute() else config.ROOT/path,value+'\n')
        print(label+'已保存到服务端私密文件')
    if args.discover_zone:
        client=Cloudflare(dict(mail,zone_id='0'*32),config.secret(mail['api_key_file']))
        rows=client.request('zones?'+urlencode({'name':mail['domain']}))['result']
        rows=[r for r in rows if r.get('name')==mail['domain']]
        if len(rows)!=1:raise RoutingError('未找到唯一匹配的域名；请核对令牌的域名权限')
        mail['zone_id']=rows[0]['id']
        path=Path(os.environ.get('CHENGLU_INTEGRATIONS',config.ROOT/'integrations.local.json'))
        private_write(path,json.dumps(cfg,ensure_ascii=False,indent=2)+'\n');print('已保存目标域名 Zone ID')
    if args.check:
        report={'domain':mail.get('domain'),'destination':mail.get('forward_to'),'routing':False,'gmail_login':False,'real_message_verified':False,'problems':[]}
        try:Cloudflare(mail,config.secret(mail['api_key_file'])).domain(mail['domain']);report['routing']=True
        except (RoutingError,config.ConfigError,KeyError,OSError) as e:report['problems'].append(str(e))
        client=None
        try:
            if cfg.get('pickup',{}).get('imap_host')!='imap.gmail.com' or forwarded.get('login_address')!=mail.get('forward_to'):raise config.ConfigError('Gmail 目标配置不一致')
            password=config.secret(forwarded.get('password_file','')).replace(' ','')
            client=imaplib.IMAP4_SSL('imap.gmail.com',993,ssl_context=ssl.create_default_context(),timeout=10)
            client.login(forwarded['login_address'],password);status,_=client.select('INBOX',readonly=True)
            report['gmail_login']=status=='OK'
        except (imaplib.IMAP4.error,OSError,config.ConfigError,KeyError):report['problems'].append('Gmail 程序收信未接通，需核对应用专用密码及两步验证')
        finally:
            if client:
                try:client.logout()
                except Exception:pass
        print(json.dumps(report,ensure_ascii=False,indent=2))
        if not report['routing'] or not report['gmail_login']:raise SystemExit(2)
if __name__=='__main__':
    try:main()
    except (RoutingError,config.ConfigError,OSError) as e:raise SystemExit(str(e))
