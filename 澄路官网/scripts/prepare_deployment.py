#!/usr/bin/env python3
"""Build a source-only release into a NEW directory; never copy live data or keys."""
import argparse,hashlib,json,os,shutil,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from runtime_config import domain,RuntimeConfigError

PYTHON_FILES=('customer_assignments.py','claude_refunds.py','claude_coverage.py','client_login.py','client_login_mail.py','client_forwarded_mail.py','account_replacement.py','server.py','operations.py','operations_dashboard.py','registration.py','pickup.py','mailbox_codes.py','customer_login_mail.py','account_login.py',
              'mailbox_jobs.py','cloudflare_mail.py','mail_diagnostics.py','account_vault.py','payments.py','integration_config.py',
              'storefront_checkout.py','storefront_admin.py','supply_automation.py','runtime_config.py','procurement.py','email_auth.py','client_authority.py','client_reputation.py','free_ip_screening.py','launch_framework.py','service_lifecycle.py','ingress_authority.py','network_diagnostics.py','network_notices.py','ingress_transport.py','ingress_worker.py','ops_runtime.py')
STATIC_FILES=('customer-assignments-ui.js','coverage-admin-ui.js','client-login.html','client-login.js','index.html','shared.js','storefront.js','catalog.json','storefront-content.json','portal-shop.js','style.css',
              'app.js','config.js','icon.svg','account.html','admin.html','portal.css','portal.js',
              'store.js','ops-ui.js','integrations-ui.js','account-access.js','mailbox-jobs-ui.js','credentials-ui.js','procurement-ui.js','auth-mail-ui.js','client-authority-ui.js','ingress-ui.js','service-lifecycle-ui.js','claude-refunds-ui.js','storefront-admin-ui.js','portal-sync.js','registration-results-ui.js','supply-automation-ui.js','account-login-admin.js')
SCRIPT_FILES=('check_cloudflare_mail.py','database_admin.py','provision_mailboxes.py','email_domain.py','export_client_authority.py','check_delivery_prerequisites.py','check_launch_readiness.py','operate.py')
GUIDE_FILES=('官网入口执行器联调.md','Claude原生登录接入.md','README.md','接入配置指南.md','前后台联动使用说明.md','账号供给自动化说明.md','注册取件与客户端联动.md','注册结果字段与适配.md',
             '支付宝扫码接入说明.md','官网与客户端统一授权接入.md','integrations.example.json')

def build(output,hostname,uid=None,gid=None,source=ROOT,app_port=18478):
    hostname=domain(hostname)
    uid=os.getuid() if uid is None else uid;gid=os.getgid() if gid is None else gid
    if type(uid) is not int or type(gid) is not int or uid<=0 or gid<=0:raise ValueError('请使用非 root 运行用户的正整数 UID/GID')
    if type(app_port) is not int or not 1024<=app_port<=65535:raise ValueError('应用回环端口必须为 1024 至 65535 的整数')
    output=Path(output).absolute();source=Path(source).resolve()
    if output.exists() or output.is_symlink():raise ValueError('输出目录已存在；请选择新目录，不覆盖已有数据')
    sources=[(source/x,Path('app')/x) for x in PYTHON_FILES]
    sources += [(source/'dist'/x,Path('app/dist')/x) for x in STATIC_FILES]
    sources += [(source/'scripts'/x,Path('app/scripts')/x) for x in SCRIPT_FILES]
    sources += [(source/'ops/launch-plan.json',Path('app/ops/launch-plan.json')),
                (source/'ops/launch-evidence.example.json',Path('app/ops/launch-evidence.json'))]
    sources += [(source/x,Path('app')/x) for x in GUIDE_FILES]
    sources += [(source/'deploy'/x,Path(x)) for x in ('Dockerfile','compose.yaml','compose.existing-proxy.yaml','Caddyfile','.dockerignore','部署运行说明.md','复用现有服务器.md','运维启用与恢复.md','chenglu-backup.timer','chenglu-health.timer')]
    templates=('nginx-http.conf','nginx-https.conf','chenglu.service','chenglu-backup.service','chenglu-health.service')
    sources += [(source/'deploy'/(x+'.template'),Path(x)) for x in templates]
    sources += [(source/'deploy/ops.example.json',Path('ops.example.json'))]
    for path,_ in sources:
        if not path.is_file() or path.is_symlink() or not path.resolve().is_relative_to(source):raise ValueError('部署源文件缺失或包含不允许的符号链接')
    output.mkdir(mode=0o700,parents=True)
    manifest={}
    for path,relative in sources:
        target=output/relative;target.parent.mkdir(parents=True,exist_ok=True)
        if relative.name in templates or relative.name=='ops.example.json':target.write_text(path.read_text().replace('__DOMAIN__',hostname).replace('__PORT__',str(app_port)))
        else:shutil.copyfile(path,target)
        target.chmod(0o644)
        manifest[str(relative)]=hashlib.sha256(target.read_bytes()).hexdigest()
    dependencies=(source/'requirements-integrations.lock.txt').read_text().splitlines()
    dependencies=[line for line in dependencies if not line.startswith(('playwright==','greenlet==','pyee=='))]
    lock=output/'app/requirements-runtime.txt';lock.write_text('\n'.join(dependencies)+'\n');lock.chmod(0o644)
    manifest['app/requirements-runtime.txt']=hashlib.sha256(lock.read_bytes()).hexdigest()
    for relative in ('runtime','runtime/data','runtime/private','runtime/private/secrets','runtime/backups','runtime/ops','runtime/backup-secrets'):
        (output/relative).mkdir(mode=0o700,exist_ok=True)
    config=output/'runtime/private/integrations.json'
    with os.fdopen(os.open(config,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),'w') as stream:
        json.dump({'public_base_url':'https://'+hostname},stream,indent=2)
    with os.fdopen(os.open(output/'.env',os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),'w') as stream:
        stream.write(f'CHENGLU_DOMAIN={hostname}\nCHENGLU_UID={uid}\nCHENGLU_GID={gid}\nCHENGLU_APP_PORT={app_port}\nCHENGLU_CLIENT_AUTHORITY=1\n')
    env=output/'service.env'
    env.write_text('CHENGLU_PRODUCTION=1\nCHENGLU_SECURE_COOKIE=1\nCHENGLU_CLIENT_AUTHORITY=1\nCHENGLU_ALLOWED_HOSTS='+hostname+','+hostname+':443\nCHENGLU_DATA_DIR=/srv/chenglu/runtime/data\nCHENGLU_INTEGRATIONS=/srv/chenglu/runtime/private/integrations.json\n')
    env.chmod(0o600);manifest['service.env']=hashlib.sha256(env.read_bytes()).hexdigest()
    (output/'release-manifest.json').write_text(json.dumps({'format':1,'files':manifest,'live_data_included':False},ensure_ascii=False,indent=2))
    return {'files':len(manifest),'output':str(output),'live_data_included':False}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',required=True,type=Path);parser.add_argument('--domain',required=True)
    parser.add_argument('--uid',type=int);parser.add_argument('--gid',type=int);parser.add_argument('--app-port',type=int,default=18478);args=parser.parse_args()
    try:print(json.dumps(build(args.output,args.domain,args.uid,args.gid,app_port=args.app_port),ensure_ascii=False))
    except (ValueError,OSError,RuntimeConfigError) as error:raise SystemExit(str(error))

if __name__=='__main__':main()
