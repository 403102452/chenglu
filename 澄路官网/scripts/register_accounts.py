#!/usr/bin/env python3
"""Portable operator-assisted official signup queue. Dry-run unless --apply."""
import argparse,json,os,re,tempfile,sys,time,datetime,ipaddress,http.cookiejar,urllib.request,urllib.error
from pathlib import Path
from urllib.parse import urlparse
START={'claude':'https://claude.ai/','gpt':'https://chatgpt.com/auth/login','antigravity':'https://accounts.google.com/signup','muse':'https://muse.ai/'}
HOSTS={'claude':{'claude.ai','accounts.claude.ai'},'gpt':{'chatgpt.com','auth.openai.com','auth0.openai.com'},'antigravity':{'accounts.google.com','myaccount.google.com'},'muse':{'muse.ai','www.muse.ai','auth.meta.com','www.meta.com'}}
CLAUDE_ACCOUNT_VERIFICATION=re.compile(r'您的账户无法使用\s*Claude\s*的回复|在您完成账户验证之前|your account can.t receive replies|complete.{0,30}(?:identity|account) verification|account.{0,20}(?:suspended|disabled|deactivated)',re.I)

def jobs_from(path):
    data=json.loads(Path(path).read_text())
    if data.get('format')!=1 or not isinstance(data.get('jobs'),list) or len(data['jobs'])>100:raise ValueError('任务文件格式不正确')
    seen=set()
    for j in data['jobs']:
        if not isinstance(j,dict) or not re.fullmatch(r'RJ[a-f0-9]{24}',j.get('job_id','')) or j['job_id'] in seen:raise ValueError('任务编号重复或无效')
        if j.get('product_id') not in START or j.get('start_url')!=START[j['product_id']]:raise ValueError('任务不是支持的官方注册入口')
        if not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',j.get('email','')):raise ValueError('邮箱格式不正确')
        seen.add(j['job_id'])
    return data['jobs']

def write_report(path,results):
    path=Path(path);path.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
    fd,tmp=tempfile.mkstemp(dir=path.parent,prefix='.registration-')
    try:
        with os.fdopen(fd,'w') as f:json.dump({'format':1,'results':results},f,ensure_ascii=False,indent=2)
        os.replace(tmp,path);os.chmod(path,0o600)
    finally:
        if Path(tmp).exists():Path(tmp).unlink()

def save_report(path,results):
    write_report(path,results)
    path=Path(path);chunks=[];current=[]
    for result in results:
        candidate=current+[result]
        if current and len(json.dumps({'format':1,'results':candidate},ensure_ascii=False,indent=2).encode())>28000:
            chunks.append(current);current=[]
        current.append(result)
    if current:chunks.append(current)
    if len(chunks)>1:
        for index,chunk in enumerate(chunks,1):write_report(path.with_name(path.stem+'-part-'+str(index).zfill(3)+'.json'),chunk)

def assist_email(page,job):
    if urlparse(page.url).hostname not in HOSTS[job['product_id']]:return '当前不在已允许的官方页面，请人工核实。'
    if page.locator('input[type="checkbox"]').count():return '页面可能包含协议确认，请人工完成后继续。'
    for locator in (page.locator('input[type="email"]'),page.locator('input[autocomplete="email"]')):
        visible=[el for el in locator.all() if el.is_visible() and el.is_editable()]
        if len(visible)==1:
            visible[0].fill(job['email'])
            body=page.locator('body').inner_text()
            if re.search(r'captcha|verify you are human|验证码|人机验证|agree|accept|terms|同意|条款',body,re.I):
                return '已填写邮箱；页面含验证或条款，请人工核对并继续。'
            buttons=page.get_by_role('button',name=re.compile(r'^(Continue|Next|继续|下一步)$',re.I)).all()
            buttons=[b for b in buttons if b.is_visible() and b.is_enabled()]
            if len(buttons)==1:
                buttons[0].click()
                return '已填写邮箱并进入下一步。验证码、密码与协议确认仍在浏览器中处理。'
            return '已填写邮箱。请核对并点击下一步；验证码、密码和协议由你在页面完成。'
    return '当前未识别到唯一邮箱输入框，请先选择注册或使用已有邮箱。'

def assist_mail_code(page,job,settings,since=None):
    """One authorized mailbox read when the official page exposes an OTP field."""
    cfg=settings.get('mailboxes',{}).get(job['email'],{})
    shared=settings.get('forwarded_mailbox',{})
    if not cfg and shared and job['email'].rsplit('@',1)[-1]==shared.get('domain'):
        cfg=dict(shared,allowed_senders=shared.get('allowed_senders',{}).get(job['product_id'],[]))
    if not cfg.get('password_file'):return '未配置此邮箱自动取件；注册任务仍可继续。'
    if urlparse(page.url).hostname not in HOSTS[job['product_id']]:return '当前不在官方页面，不读取验证码。'
    body=page.locator('body').inner_text()
    if re.search(r'captcha|verify you are human|人机验证|agree|accept|terms|同意|条款',body,re.I) or page.locator('input[type="checkbox"]').count():
        return '页面包含人机验证或条款确认，自动取件不继续提交。'
    candidates=[x for x in page.locator('input[autocomplete="one-time-code"]').all() if x.is_visible() and x.is_editable()]
    link_pending=job['product_id']=='claude' and bool(re.search(r'check.{0,30}(?:email|inbox)|sent.{0,30}(?:email|link)|检查.{0,10}邮箱|查收.{0,10}邮件',body,re.I))
    if len(candidates)!=1 and not link_pending:return '当前没有唯一验证码输入框或明确的邮件登录等待提示，不自动取件。'
    secret_path=Path(cfg['password_file']).expanduser()
    if not secret_path.is_file() or (os.name!='nt' and secret_path.stat().st_mode&0o077):return '邮箱凭据文件不存在或权限过宽。'
    sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
    from mailbox_codes import read_email,MailboxError,sender_options
    try:result=read_email(job['email'],secret_path.read_text().strip(),cfg.get('allowed_senders',[]),host=cfg.get('imap_host','imap.migadu.com'),login_address=cfg.get('login_address'),since=since,allow_claude_links=job['product_id']=='claude',**sender_options(cfg,job['product_id']))
    except MailboxError as error:return str(error)
    if result.get('login_url'):
        from mailbox_codes import official_claude_link
        if not official_claude_link(result['login_url']):return '邮件链接不是已支持的 Claude 官方登录地址。'
        page.goto(result['login_url'],wait_until='domcontentloaded',timeout=30000)
        return '已从指定邮箱打开 Claude 官方登录链接，仍需核验账号状态。'
    if not result.get('code'):return result['note']
    if len(candidates)!=1:return '已收到邮件验证码，但当前页面没有唯一输入框。'
    candidates[0].fill(result['code'])
    return '已从指定自有邮箱读取并填入验证码。请核对官方页面；未绕过人机验证、未代替条款确认。'

def capture_exit_ip(context):
    """Measure the same browser context's route; no credentials sent to the IP service."""
    tab=context.new_page()
    try:
        tab.goto('https://api.ipify.org?format=json',wait_until='domcontentloaded',timeout=10000)
        return str(ipaddress.ip_address(json.loads(tab.locator('body').inner_text())['ip']))
    except Exception:return ''
    finally:tab.close()

def own_claude_session(context,job):
    if job['product_id']!='claude':return ''
    values=[c['value'] for c in context.cookies('https://claude.ai/') if c.get('name')=='sessionKey' and c.get('domain','').lstrip('.')=='claude.ai' and c.get('secure') is True]
    return values[0] if len(values)==1 and 0<len(values[0])<=4096 and not any(x.isspace() for x in values[0]) else ''

def automatic_steps(page,context,job,settings,seconds):
    """Bounded official-page assistance; never dismisses challenges or accepts terms."""
    since=int(time.time());deadline=time.monotonic()+seconds;last='未识别到可继续的官方步骤';email_attempted=False;code_attempted=False
    while time.monotonic()<deadline:
        if urlparse(page.url).hostname not in HOSTS[job['product_id']]:return 'needs_action','页面离开已知官方域名，已停止'
        body=page.locator('body').inner_text()
        if job['product_id']=='claude' and CLAUDE_ACCOUNT_VERIFICATION.search(body):return 'needs_action','官方要求账号验证或显示账号受限，尚不能确认注册账号可用；请在后台核对'
        if re.search(r'captcha|verify you are human|人机验证|agree|accept.{0,20}terms|同意|条款|phone number|手机号',body,re.I) or page.locator('input[type="checkbox"]').count():return 'needs_action','需要处理官方验证、协议或手机号步骤；浏览器档案已保留'
        identity=page.get_by_text(job['email'],exact=True)
        if job['product_id']=='claude' and any(x.is_visible() for x in identity.all()) and own_claude_session(context,job) and page.locator('[contenteditable="true"]').count():
            return 'registered','执行环境已核对官方页面邮箱、会话和聊天输入区；记录本次核验时间，未独立核实平台创建时间或会员权益'
        if not email_attempted:
            last=assist_email(page,job);email_attempted=True
        if not code_attempted:
            last=assist_mail_code(page,job,settings,since)
            if last.startswith('已从指定'):
                code_attempted=True
                if last.startswith('已从指定邮箱打开'):continue
                if re.search(r'captcha|verify you are human|人机验证|agree|accept|terms|同意|条款',page.locator('body').inner_text(),re.I) or page.locator('input[type="checkbox"]').count():return 'needs_action','邮件验证后出现需要本人处理的官方步骤'
                buttons=[x for x in page.get_by_role('button',name=re.compile(r'^(Continue|Verify|Next|继续|验证|下一步)$',re.I)).all() if x.is_visible() and x.is_enabled()]
                if len(buttons)==1:buttons[0].click()
            elif '未配置' in last or '权限过宽' in last:return 'needs_action',last
        page.wait_for_timeout(3000)
    return 'needs_action','自动步骤已到等待上限：'+last

def submit_results(results,settings):
    cfg=settings.get('portal',{});base=cfg.get('base_url','').rstrip('/');url=urlparse(base)
    if url.scheme not in ('http','https') or not url.hostname or url.username or url.password or url.path or url.query or url.fragment or (url.scheme=='http' and url.hostname not in ('127.0.0.1','localhost')):raise ValueError('结果回填地址须为 HTTPS 官网根地址，或本机测试地址')
    secret=Path(cfg.get('password_file','')).expanduser()
    if not secret.is_file() or (os.name!='nt' and secret.stat().st_mode&0o077):raise ValueError('结果回填管理员凭据文件缺失或权限过宽')
    password=secret.read_text().strip();csrf=''
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self,req,fp,code,msg,headers,newurl):return None
    opener=urllib.request.build_opener(NoRedirect(),urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    def post(path,payload):
        req=urllib.request.Request(base+path,data=json.dumps(payload).encode(),headers={'Content-Type':'application/json','X-CSRF-Token':csrf})
        try:
            with opener.open(req,timeout=20) as response:return json.load(response)
        except urllib.error.HTTPError as e:raise ValueError('后台回填返回 HTTP '+str(e.code)+'；本地结果保留，可从后台导入') from None
        except (urllib.error.URLError,TimeoutError):raise ValueError('后台回填未确认完成，本地结果保留；重试前核对后台') from None
    auth=post('/api/login',{'email':cfg.get('email',''),'password':password});csrf=auth.get('csrf','')
    if not csrf:raise ValueError('后台登录未返回有效会话')
    try:
        # Small batches stay under the portal request limit; imports are idempotent.
        for row in results:post('/api/admin/registration/import',{'format':1,'results':[row],'password':password,'credentials_confirmed':True})
    finally:
        try:post('/api/logout',{})
        except Exception:pass

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--jobs',required=True);p.add_argument('--output',default='registration-results/results.json');p.add_argument('--profiles');p.add_argument('--proxy');p.add_argument('--config',default='registration-config.json');p.add_argument('--limit',type=int,default=1);p.add_argument('--apply',action='store_true');p.add_argument('--auto',action='store_true',help='限时执行普通注册步骤，遇到挑战保存待处理');p.add_argument('--wait-seconds',type=int,default=120);p.add_argument('--capture-session-key',action='store_true',help='成功核对后仅收录本任务 Claude 浏览器档案的 sessionKey');p.add_argument('--submit',action='store_true',help='通过配置的管理员会话自动回填后台');args=p.parse_args()
    jobs=jobs_from(args.jobs)
    settings=json.loads(Path(args.config).read_text()) if Path(args.config).is_file() else {}
    if not isinstance(settings,dict):raise ValueError('注册环境配置必须是 JSON 对象')
    args.proxy=args.proxy if args.proxy is not None else settings.get('proxy_server','')
    args.profiles=args.profiles or settings.get('profile_root','.registration-profiles')
    if not isinstance(args.proxy,str) or not isinstance(args.profiles,str):raise ValueError('注册环境配置格式错误')
    if not 1<=args.limit<=100:p.error('--limit 必须是 1 至 100')
    if not 10<=args.wait_seconds<=300:p.error('--wait-seconds 必须为 10 至 300')
    if args.proxy and (urlparse(args.proxy).scheme not in ('http','https','socks5') or urlparse(args.proxy).username):p.error('代理使用不含账号密码的 http/https/socks5 地址')
    if not args.apply:
        print(json.dumps({'mode':'dry-run','jobs':len(jobs),'products':sorted({j['product_id'] for j in jobs}),'next':'确认环境后加 --apply；默认每次处理 1 个，--limit 可调整。'},ensure_ascii=False,indent=2));return
    from playwright.sync_api import sync_playwright
    report=Path(args.output);results=[]
    if report.exists():
        previous=json.loads(report.read_text())
        if previous.get('format')!=1:raise ValueError('已有结果文件格式错误')
        results=previous.get('results',[])
    if args.submit and results:submit_results(results,settings)
    done={r['job_id'] for r in results};root=Path(args.profiles).resolve();root.mkdir(parents=True,exist_ok=True,mode=0o700);os.chmod(root,0o700)
    with sync_playwright() as pw:
        for job in [j for j in jobs if j['job_id'] not in done][:args.limit]:
            profile=root/job['job_id'];profile.mkdir(mode=0o700,exist_ok=True)
            context=pw.chromium.launch_persistent_context(str(profile),headless=False,proxy={'server':args.proxy} if args.proxy else None)
            page=context.pages[0] if context.pages else context.new_page()
            try:
                exit_ip=capture_exit_ip(context)
                page.goto(START[job['product_id']],wait_until='domcontentloaded',timeout=60000)
                print('\n任务：'+job['product_id']+' / '+job['email'])
                if args.auto:
                    outcome,note=automatic_steps(page,context,job,settings,args.wait_seconds)
                else:
                    print(assist_email(page,job));print(assist_mail_code(page,job,settings))
                    print('官方浏览器完成后：a 填邮箱；c 填邮件验证码；r 确认成功；s 稍后处理；f 失败；q 暂停。')
                    while True:
                        command=input('操作 [a/c/r/s/f/q]：').strip().lower()
                        if command=='a':print(assist_email(page,job));continue
                        if command=='c':print(assist_mail_code(page,job,settings));continue
                        if command=='q':return
                        if command not in ('r','s','f'):continue
                        if command=='r':
                            if urlparse(page.url).hostname not in HOSTS[job['product_id']]:print('请回到官方页面核对注册结果。');continue
                            if input('在官方账号页核对后输入完整邮箱：').strip().lower()!=job['email'].lower():print('邮箱不匹配。');continue
                        note=input('结果或待处理原因（不要填写密码或验证码）：').strip()
                        if not note or len(note)>1000 or re.search(r'sk-ant-sid|[?&]key=',note,re.I):print('请填写不含凭据的说明。');continue
                        outcome={'r':'registered','s':'needs_action','f':'failed'}[command];break
                if outcome=='registered':note=note[:850]+'；IP 为浏览器出口检测值，时间为本次成功核验时间，非官方创建时间'
                row={'job_id':job['job_id'],'email':job['email'],'product_id':job['product_id'],'outcome':outcome,'note':note,'registration_ip':exit_ip,'registered_at':datetime.datetime.now(datetime.timezone.utc).isoformat() if outcome=='registered' else ''}
                if args.capture_session_key and outcome=='registered':
                    key=own_claude_session(context,job)
                    if key:row['credentials']={'session_key':key}
                results.append(row);save_report(report,results)
                if args.submit:submit_results([row],settings)
                print('结果已保存'+('并回填后台' if args.submit else '，可导入后台')+'：'+outcome+'。会员仍需充值和验收。')
            except Exception as error:
                if not any(r['job_id']==job['job_id'] for r in results):
                    row={'job_id':job['job_id'],'email':job['email'],'product_id':job['product_id'],'outcome':'needs_action','note':'执行环境未完成（'+type(error).__name__+'），请检查浏览器档案后重新导出任务'}
                    results.append(row);save_report(report,results)
                raise ValueError('此任务未完成或回填未确认；已保留本地报告，不自动重试注册') from None
            finally:context.close()
    print('将结果 JSON 导入后台「账号供给」。浏览器档案含登录状态，请勿上传或交给客户。')
if __name__=='__main__':
    try:main()
    except (ValueError,OSError) as e:raise SystemExit(str(e))
