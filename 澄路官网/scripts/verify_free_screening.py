#!/usr/bin/env python3
"""Isolated HTTP -> Swift acceptance with the real public snapshot. No user accounts."""
import base64,json,os,sys,subprocess,tempfile
from pathlib import Path
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[1]
sys.path[:0]=[str(ROOT),str(ROOT/'tests')]
from test_screening_reputation import ScreeningReputation,app
import free_ip_screening as free

def main():
    data, _=free.load()
    snapshot=free.snapshot_path()
    binary=ROOT.parent/'澄路/.build/free-ip-tests'
    if not binary.is_file():raise SystemExit('先编译 Tests/free_ip_screening/main.swift')
    checks=[]
    ScreeningReputation.setUpClass()
    case=ScreeningReputation();case.setUp()
    try:
        _,device,request=case.fixture()
        with patch.dict(os.environ,{'CHENGLU_FREE_IP_DATA':str(snapshot),'CHENGLU_IP_PROVIDER':'free'}),tempfile.TemporaryDirectory(prefix='chenglu-free-receipt-') as folder:
            target=Path(folder);(target/'key.pem').write_text(app.client_authority.public_key(app.DATA))
            bad=next(ip for ip,count in data['blocklist'].items() if count>=3)
            for ip,expected in [('1.1.1.1','passed'),(bad,'excluded')]:
                code,result=case.call_device(device,'screening-reputation',dict(request,ip=ip));assert code==200
                value=json.loads(base64.b64decode(result['data']['payload']));assert value['verdict']==expected
                (target/'receipt.json').write_text(json.dumps(result['data']));(target/'context.json').write_text(json.dumps(value))
                outcome=subprocess.run([str(binary),folder],capture_output=True,text=True,timeout=10,check=True)
                checks.append({'ip':ip,'verdict':value['verdict'],'datasetId':value['datasetId'],'swift':outcome.stdout.strip()})
            code,_=case.call_device(device,'screening-reputation',dict(request,ip='10.0.0.1'));assert code==400
            checks.append({'privateIP':'rejected','status':code})
    finally:
        case.tearDown();ScreeningReputation.tearDownClass()
    result={'scope':'临时测试账号与订单、真实公开数据；HTTP设备签名由Swift客户端验证，不操作真实用户或系统网络','checks':checks}
    (ROOT/'test-output/free-screening-http-swift.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
    print(json.dumps(result,ensure_ascii=False,indent=2))
if __name__=='__main__':main()
