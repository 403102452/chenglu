#!/usr/bin/env python3
"""Read Migadu domain DNS records or diagnostics. Does not modify DNS."""
import argparse,json,re,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from scripts.provision_mailboxes import Migadu,ProviderError
from integration_config import load,secret,ConfigError
p=argparse.ArgumentParser(description=__doc__);p.add_argument('command',choices=['records','check']);args=p.parse_args()
try:
    conf=load().get('mail',{});domain=conf.get('domain','')
    if not re.fullmatch(r'(?:[a-z0-9][a-z0-9-]*\.)+[a-z]{2,}',domain):raise ConfigError('请先填写 mail.domain')
    provider=Migadu(conf['user'],secret(conf['api_key_file']))
    result=provider.request('domains/'+domain+('/records' if args.command=='records' else '/diagnostics'))
    if result is None:raise ConfigError('Migadu 中尚未添加此域名，请先登录服务商后台添加 '+domain)
    print(json.dumps({'domain':domain,'result':result,'note':'将服务商返回的记录添加到百度智能云 DNS 的对应子域名；本命令不修改解析。'},ensure_ascii=False,indent=2))
except (KeyError,ConfigError,ProviderError) as error:raise SystemExit(str(error))
