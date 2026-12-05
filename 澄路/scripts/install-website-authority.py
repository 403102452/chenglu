#!/usr/bin/env python3
"""Install a PUBLIC authority pin without overwriting any existing configuration."""
import argparse,base64,json,os,re,stat
from pathlib import Path
from urllib.parse import urlsplit

def install(source,destination,allow_local_test=False):
    source=Path(source);destination=Path(destination)
    st=source.lstat()
    if not stat.S_ISREG(st.st_mode) or st.st_size>8192:raise ValueError('配置须为不超过 8KB 的普通文件')
    raw=source.read_bytes();value=json.loads(raw);url=urlsplit(value['origin'])
    if set(value)-{'origin','publicKeyPEM','instanceId','localTest'}:raise ValueError('配置包含未知字段')
    if url.username or url.password or url.query or url.fragment or url.path not in ('','/') or not url.hostname:raise ValueError('官网源地址无效')
    local=value.get('localTest') is True
    if not ((url.scheme=='https' and not local) or (allow_local_test and local and url.scheme=='http' and url.hostname=='127.0.0.1')):raise ValueError('需要正式 HTTPS 官网配置')
    if not re.fullmatch(r'\w[\w-]{15,79}',value['instanceId'],flags=re.ASCII):raise ValueError('实例标识无效')
    key=base64.b64decode(''.join(x for x in value['publicKeyPEM'].splitlines() if not x.startswith('-----')),validate=True)
    if len(key)!=44 or key[:12]!=bytes.fromhex('302a300506032b6570032100'):raise ValueError('需要 Ed25519 公钥')
    destination.mkdir(parents=True,exist_ok=True,mode=0o700)
    ds=destination.lstat()
    if not stat.S_ISDIR(ds.st_mode) or ds.st_uid!=os.getuid() or ds.st_mode&0o077:raise ValueError('目标须为当前用户所有的 0700 私有目录')
    target=destination/'website-authority.json'
    with os.fdopen(os.open(target,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600),'wb') as f:f.write(raw);f.flush();os.fsync(f.fileno())
    return {'installed':str(target.absolute()),'website':url.netloc,'local_test':local,'existing_data_changed':False}

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--source',type=Path,required=True);p.add_argument('--business-dir',type=Path,required=True);p.add_argument('--allow-local-test',action='store_true');a=p.parse_args()
    try:print(json.dumps(install(a.source,a.business_dir,a.allow_local_test),ensure_ascii=False))
    except Exception:raise SystemExit('未安装：核对公钥配置、私有目录权限及目标是否已存在。不会覆盖现有配置，请维护人员处理。')
