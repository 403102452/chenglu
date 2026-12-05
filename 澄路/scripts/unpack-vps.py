#!/usr/bin/env python3
"""Unpack an operator-exported VPS bundle locally; never execute its scripts."""
import json, os, pathlib, sys
if len(sys.argv)!=3:
    raise SystemExit('用法: python3 unpack-vps.py chenglu-vps-files.json 新的私有输出目录')
source=pathlib.Path(sys.argv[1]); target=pathlib.Path(sys.argv[2])
if source.stat().st_size>100000: raise SystemExit('文件过大')
files=json.loads(source.read_text())
if set(files)!={'config.json','chenglu-vps.service','install.sh','README.txt'} or any(not isinstance(x,str) or len(x)>50000 for x in files.values()):
    raise SystemExit('文件格式不正确')
os.umask(0o077); target.mkdir(mode=0o700,parents=False,exist_ok=False)
for name,value in files.items():
    with (target/name).open('x') as f: f.write(value)
print('已生成4个私有文件；尚未上传或执行。请阅读输出目录的 README.txt。')
