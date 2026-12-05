#!/usr/bin/env python3
import argparse,json,os,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import integration_config as config
p=argparse.ArgumentParser();p.add_argument('--init',action='store_true');args=p.parse_args()
if args.init:
    path=config.ROOT/'integrations.local.json'
    try:
        fd=os.open(path,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600)
        with os.fdopen(fd,'w') as f:f.write((config.ROOT/'integrations.example.json').read_text())
        (config.ROOT/'.secrets').mkdir(mode=0o700,exist_ok=True)
        print('已生成 integrations.local.json 与 .secrets 目录，请按接入指南填写。')
    except FileExistsError:print('配置已存在，未覆盖。')
print(json.dumps(config.readiness(),ensure_ascii=False,indent=2))
