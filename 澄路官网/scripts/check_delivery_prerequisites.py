#!/usr/bin/env python3
"""Redacted readiness inventory. Does not initialize databases or send mail."""
import argparse,json,os,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
import integration_config
import free_ip_screening
import email_auth

def manual_payment_readiness(config,automatic_enabled):
    section=config.get('manual_payment',{});channels=[];missing=[]
    for name in ('wechat','alipay'):
        filename=section.get(name+'_qr_file','')
        if not filename:continue
        try:
            path=Path(filename).expanduser();path=path if path.is_absolute() else ROOT/path
            valid=path.suffix.lower()=='.png' and path.is_file() and 8<=path.stat().st_size<=2*1024*1024
            if valid:
                with path.open('rb') as stream:valid=stream.read(8)==b'\x89PNG\r\n\x1a\n'
            if not valid:raise ValueError()
            channels.append(name)
        except (OSError,ValueError,TypeError):missing.append(name+' 收款码图片不可用')
    if not channels:missing.append('至少一张微信或支付宝 PNG 收款码')
    if not section.get('payee_name'):missing.append('收款人名称')
    selected=bool(channels or any(section.get(x+'_qr_file') for x in ('wechat','alipay'))) or not automatic_enabled
    return {'enabled':selected,'required':selected,'configured':not missing,'missing':missing,'channels':channels}
def reputation_ready():
    if os.environ.get('CHENGLU_IP_PROVIDER','free')=='free':return free_ip_screening.status()['configured']
    value=os.environ.get('CHENGLU_IPQS_KEY_FILE','')
    try:
        path=Path(value).expanduser()
        if not path.is_absolute():path=ROOT/path
        return bool(value and not path.is_symlink() and integration_config.secret(value))
    except (OSError,integration_config.ConfigError):return False
def report():
    c=integration_config.load();ready=integration_config.readiness(c)
    options=email_auth.public_options()
    services={name:{k:v for k,v in value.items() if k in ('enabled','configured','missing')} for name,value in ready.items()}
    for name,service in services.items():
        service['required']=service['enabled'] or name in ('mail','pickup')
    services['auth_mail']['required']=bool(services['auth_mail']['enabled'] or options['registration_requires_code'])
    services['manual_payment']=manual_payment_readiness(c,any(services[x]['enabled'] for x in ('wechat','alipay')))
    return {'scope':'configuration-only; no network or payment performed',
      'website_authority_enabled':os.environ.get('CHENGLU_CLIENT_AUTHORITY')=='1',
      'services':services,
      'registration':options,
      'ip_reputation_configured':reputation_ready(),
      'network_acceptance':'not_run_requires_owned_endpoint_and_test_device',
      'mail_acceptance':'not_run_by_this_check; incoming_login_mail_is_separate_from_website_sending',
      'outbound_mail_acceptance':'not_run_by_this_check' if services['auth_mail']['required'] else 'not_required_for_selected_mode',
      'payment_acceptance':'not_run_by_this_check; manual_mode_requires_actual_receipt_confirmation',
      'deployment_acceptance':'not_run_requires_target_server_and_https'}
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--output',type=Path);a=p.parse_args();value=json.dumps(report(),ensure_ascii=False,indent=2)
    if a.output:
        with os.fdopen(os.open(a.output,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),'w') as f:f.write(value+'\n')
    else:print(value)
