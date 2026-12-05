#!/usr/bin/env python3
"""Export the website's PUBLIC trust configuration; no private keys or live grants."""
import argparse,json,os,sys,uuid
from pathlib import Path
from urllib.parse import urlsplit
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
import client_authority

def export(directory,origin,output,local_test=False):
    url=urlsplit(origin)
    if url.username or url.password or url.query or url.fragment or url.path not in ('','/') or not url.hostname:raise ValueError('需要完整且无路径、用户信息的官网源地址')
    if not ((url.scheme=='https' and not local_test) or (local_test and url.scheme=='http' and url.hostname=='127.0.0.1')):raise ValueError('正式官网必须使用 HTTPS；本机测试须显式指定')
    output=Path(output)
    config={'origin':origin.rstrip('/'),'publicKeyPEM':client_authority.public_key(directory),'instanceId':str(uuid.uuid4())}
    if local_test:config['localTest']=True
    output.parent.mkdir(parents=True,exist_ok=True)
    with os.fdopen(os.open(output,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),'w') as stream:json.dump(config,stream,ensure_ascii=False,indent=2)
    return {'output':str(output.absolute()),'private_keys_included':False,'local_test':local_test}

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--data-dir',required=True,type=Path);p.add_argument('--origin',required=True);p.add_argument('--output',required=True,type=Path);p.add_argument('--local-test',action='store_true');a=p.parse_args()
    try:print(json.dumps(export(a.data_dir,a.origin,a.output,a.local_test),ensure_ascii=False))
    except Exception:raise SystemExit('导出未完成：核对数据目录配套密钥、官网地址和新的输出路径。没有覆盖现有文件。')
