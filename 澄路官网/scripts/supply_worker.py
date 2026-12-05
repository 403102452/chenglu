#!/usr/bin/env python3
"""Consume the supply queue using isolated, owned browser profiles; journal before side effects."""
import argparse,datetime,hashlib,http.cookiejar,json,os,re,sys,time,urllib.error,urllib.request
from pathlib import Path
from urllib.parse import urlparse
from register_accounts import START,HOSTS,CLAUDE_ACCOUNT_VERIFICATION,automatic_steps,capture_exit_ip,own_claude_session,write_report

class RetryableError(ValueError):pass
class SessionExpired(ValueError):pass

class Portal:
    def __init__(self,settings):
        cfg=settings.get('portal',{});self.base=cfg.get('base_url','').rstrip('/');u=urlparse(self.base)
        if u.scheme not in ('http','https') or not u.hostname or u.username or u.password or u.path or u.query or u.fragment or (u.scheme=='http' and u.hostname not in ('127.0.0.1','localhost')):raise ValueError('后台地址须为 HTTPS 根地址或本机地址')
        path=Path(cfg.get('password_file','')).expanduser()
        if not path.is_file() or path.is_symlink() or (os.name!='nt' and path.stat().st_mode&0o077):raise ValueError('管理员密码文件缺失或权限过宽（须 600）')
        self.password=path.read_text().strip();self.csrf=''
        class NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self,*args,**kwargs):return None
        self.opener=urllib.request.build_opener(NoRedirect(),urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
        auth=self.post('/api/login',{'email':cfg.get('email',''),'password':self.password});self.csrf=auth.get('csrf','')
        if not self.csrf or auth.get('user',{}).get('role')!='admin':raise ValueError('需要有效管理员会话')
    def post(self,path,data):
        req=urllib.request.Request(self.base+path,data=json.dumps(data).encode(),headers={'Content-Type':'application/json','X-CSRF-Token':self.csrf})
        try:
            with self.opener.open(req,timeout=25) as r:return json.load(r)
        except urllib.error.HTTPError as e:
            error=SessionExpired if e.code==401 and path!='/api/login' else RetryableError if e.code in (429,500,502,503,504) else ValueError
            raise error('后台请求返回 HTTP '+str(e.code)+'，任务日志已保留') from None
        except (urllib.error.URLError,TimeoutError):raise RetryableError('后台暂不可达，任务日志已保留') from None
    def complete(self,task,result):return self.post('/api/admin/supply/complete',{'id':task['id'],'token':task['token'],'result':result,'password':self.password})
    def close(self):
        try:self.post('/api/logout',{})
        except Exception:pass
        self.password=''

def health_page(page,context,job):
    if urlparse(page.url).hostname not in HOSTS[job['product_id']]:return {'outcome':'unknown','note':'页面离开已支持的官方域名，未判断账号状态'}
    if job['product_id'] not in ('claude','gpt'):return {'outcome':'unsupported','note':'此产品尚无已验证的页面检测适配器'}
    body=page.locator('body').inner_text()
    if re.search(r'captcha|verify you are human|人机验证|access denied|temporarily unavailable|try again later',body,re.I):return {'outcome':'unknown','note':'网络、临时限制或验证页面，不能据此认定账号失效'}
    identity=any(x.is_visible() for x in page.get_by_text(job['email'],exact=True).all())
    if identity and re.search(r'account.{0,25}(?:suspended|disabled|deactivated)|账号.{0,8}(?:停用|封禁)',body,re.I):return {'outcome':'restricted','note':'官方页面显示该账号受限，需人工核查原因'}
    if job['product_id']=='claude' and CLAUDE_ACCOUNT_VERIFICATION.search(body):return {'outcome':'unknown','note':'官方要求账号验证，不能标记为可用；需后台处理，未据此认定封禁'}
    composer=any(x.is_visible() for x in page.locator('[contenteditable="true"],textarea').all())
    session=bool(own_claude_session(context,job)) if job['product_id']=='claude' else True
    if identity and composer and session:return {'outcome':'alive','note':'本次官方页面身份匹配且交互输入区可见；未发送消息，不代表付费权益或持续可用'}
    login=any(x.is_visible() for x in page.locator('input[type="email"],input[type="password"]').all())
    if login and not identity:return {'outcome':'login_required','note':'当前浏览器会话需要重新登录；不等于账号已封禁'}
    return {'outcome':'unknown','note':'未同时取得邮箱身份与已登录界面证据，保持未知'}

def interrupted(task):
    result={'outcome':'needs_action' if task['kind']=='register' else 'unknown','note':'执行器中断，未重放注册动作；请检查保留的浏览器档案后继续'}
    if task['kind']=='register':result.update({k:task['job'][k] for k in ('job_id','email','product_id')})
    return result

def execute(task,settings,pw):
    job=task['job'];root=Path(settings.get('profile_root','.registration-profiles')).resolve();profile=root/task['profile_id']
    if not re.fullmatch(r'(?:RJ[a-f0-9]{24}|A[a-f0-9]{16})',task['profile_id']):raise ValueError('无效浏览器档案编号')
    if task['kind']=='health' and not profile.is_dir():return {'outcome':'unknown','note':'执行器没有此账号的已登录浏览器档案，需要在同一执行环境完成登录'}
    root.mkdir(mode=0o700,parents=True,exist_ok=True);os.chmod(root,0o700);profile.mkdir(mode=0o700,exist_ok=True)
    proxy=settings.get('proxy_server','')
    if proxy and (urlparse(proxy).scheme not in ('http','https','socks5') or urlparse(proxy).username):raise ValueError('代理地址格式错误，请使用本机代理入口')
    kwargs={'headless':False,'proxy':{'server':proxy} if proxy else None}
    context=pw.chromium.launch_persistent_context(str(profile),**kwargs)
    try:
        page=context.pages[0] if context.pages else context.new_page()
        ip=capture_exit_ip(context) if task['kind']=='register' else ''
        page.goto(START[job['product_id']],wait_until='domcontentloaded',timeout=60000)
        if task['kind']=='health':
            page.wait_for_timeout(3000);return health_page(page,context,job)
        outcome,note=automatic_steps(page,context,job,settings,120)
        result={k:job[k] for k in ('job_id','email','product_id')};result.update(outcome=outcome,note=note,registration_ip=ip,registered_at=datetime.datetime.now(datetime.timezone.utc).isoformat() if outcome=='registered' else '')
        if outcome=='registered':
            key=own_claude_session(context,job)
            if key:result['credentials']={'session_key':key}
        return result
    finally:context.close()

def read_journal(path):
    # write_report's common envelope also protects this journal with atomic 0600 writes.
    raw=json.loads(path.read_text());return raw['results']

# Normalize envelopes when iterating recover, without changing legacy report helpers.
def save_journal(path,item):write_report(path,item)

def recover(portal,journal):
    for path in sorted(journal.glob('ST*.json')):
        item=read_journal(path)
        if item.get('submitted'):continue
        if not item.get('result'):item['result']=interrupted(item['task']);save_journal(path,item)
        portal.complete(item['task'],item['result']);item['submitted']=True;save_journal(path,item)

def consume(settings,root,worker,limit,watch,playwright_factory):
    portal=None
    try:
        while True:
            delay=15
            try:
                if portal is None:portal=Portal(settings)
                recover(portal,root)
                with playwright_factory() as pw:
                    for _ in range(limit):
                        task=portal.post('/api/admin/supply/claim',{'worker_id':worker})['task']
                        if task is None:break
                        path=root/(task['id']+'.json');item={'task':task,'submitted':False};save_journal(path,item)
                        try:result=execute(task,settings,pw)
                        except Exception:result=interrupted(task)
                        item['result']=result;save_journal(path,item);portal.complete(task,result);item['submitted']=True;save_journal(path,item)
                        print(task['id']+'：'+result['outcome']+'，已写回后台',flush=True)
            except SessionExpired:
                if not watch:raise
                if portal:portal.close()
                portal=None
                print('后台会话已失效，将重新登录并恢复保存结果，不重放注册动作',flush=True)
            except RetryableError:
                if not watch:raise
                delay=60
                print('后台暂不可达或限流，60 秒后重试已保存结果，不重放注册动作',flush=True)
            if not watch:break
            time.sleep(delay)
    finally:
        if portal:portal.close()

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--config',default='registration-config.json');p.add_argument('--apply',action='store_true');p.add_argument('--watch',action='store_true');p.add_argument('--limit',type=int,default=1);args=p.parse_args()
    settings=json.loads(Path(args.config).read_text())
    if not 1<=args.limit<=100:raise ValueError('每轮上限须为 1–100')
    if not args.apply:print('预演：启动后领取后台队列，串行执行，自动写回；加 --apply 执行，--watch 持续等待。');return
    root=Path(settings.get('journal_root','.supply-journal')).resolve();root.mkdir(mode=0o700,parents=True,exist_ok=True);os.chmod(root,0o700)
    # One consumer per local profile directory. Lock remains held for this process.
    import fcntl
    lock=open(root/'worker.lock','a');os.chmod(root/'worker.lock',0o600)
    try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    except BlockingIOError:raise ValueError('此目录已有执行器运行') from None
    worker=settings.get('worker_id','mac-'+hashlib.sha256(str(root).encode()).hexdigest()[:16])
    from playwright.sync_api import sync_playwright
    consume(settings,root,worker,args.limit,args.watch,sync_playwright)
if __name__=='__main__':
    try:main()
    except (ValueError,OSError) as e:raise SystemExit(str(e))
