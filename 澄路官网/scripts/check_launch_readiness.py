#!/usr/bin/env python3
"""One entry point for the complete delivery plan. No network or data mutations."""
import argparse,json,os,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
import launch_framework
from scripts.check_delivery_prerequisites import report as configuration_report

def configuration_markdown(cfg):
    result='\n## 本机接入配置（不代表服务器现状）\n\n'
    names={'mail':'域名邮箱','pickup':'登录取件','auth_mail':'网站发信','wechat':'微信商户接口','alipay':'支付宝商户接口','manual_payment':'个人收款码'}
    for name,service in cfg.get('services',{}).items():
        state='当前未使用，无需配置' if not service.get('required',True) else '配置齐备，待实测' if service['configured'] else '缺少 '+'、'.join(service['missing'])
        result+='- '+names.get(name,name)+'：'+state+'\n'
    options=cfg.get('registration',{})
    if options.get('password_registration'):
        result+='- 客户注册：账号密码注册；'+('邮件找回已启用，待实测' if options.get('reset_available') else '密码恢复由后台核验处理，无需网站发信')+'\n'
    elif not options.get('registration_available',True):result+='- 客户注册：当前不可用，请修复所选注册方式\n'
    result+='- IP 检测：'+('检测数据或所选服务配置可用，线路仍需实测' if cfg.get('ip_reputation_configured') else '免费数据未就绪或所选服务配置缺失')+'\n'
    result+='- 实际验收：本检查不发送邮件、不收款、不切换线路，不将配置齐备记为已上线。\n'
    return result

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--plan',type=Path,default=ROOT/'ops/launch-plan.json')
    p.add_argument('--evidence',type=Path,default=ROOT/'ops/launch-evidence.json')
    p.add_argument('--phase',choices=launch_framework.PHASES,default='single_mac')
    p.add_argument('--format',choices=('json','markdown'),default='markdown')
    p.add_argument('--output',type=Path)
    a=p.parse_args()
    try:
        value=launch_framework.report(launch_framework.read_json(a.plan),launch_framework.read_json(a.evidence),a.evidence.parent/'evidence',a.phase)
        try:value['local_configuration']=configuration_report()
        except Exception:value['local_configuration']={'error':'本机配置无法读取；未输出原始异常或秘密'}
        result=json.dumps(value,ensure_ascii=False,indent=2) if a.format=='json' else launch_framework.markdown(value)
        if a.format=='markdown':
            result+=configuration_markdown(value['local_configuration'])
        if a.output:
            with os.fdopen(os.open(a.output,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600),'w') as f:f.write(result+'\n')
        else:print(result)
        sys.exit(0 if value['recorded_requirements_met'] else 2)
    except (ValueError,OSError):raise SystemExit('未生成检查结果：核对计划、证据文件及新的输出路径；没有改动现有数据。')
