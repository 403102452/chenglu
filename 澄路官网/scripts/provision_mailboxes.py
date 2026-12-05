#!/usr/bin/env python3
"""Migadu 独立邮箱创建脚本。默认预演；实际创建不会注册 AI 平台账号。"""
import argparse, base64, getpass, json, os, re, sys, time, urllib.error, urllib.request
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import server as app
import integration_config
from cloudflare_mail import RoutingError

class ProviderError(Exception):pass
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,req,fp,code,msg,headers,newurl):return None
class Migadu:
    def __init__(self,user,key):
        self.auth=base64.b64encode((user+':'+key).encode()).decode();self.opener=urllib.request.build_opener(NoRedirect())
    def request(self,path,payload=None):
        req=urllib.request.Request('https://api.migadu.com/v1/'+path,data=None if payload is None else json.dumps(payload).encode(),headers={'Authorization':'Basic '+self.auth,'Content-Type':'application/json','Accept':'application/json'})
        try:
            with self.opener.open(req,timeout=25) as r:return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code==404 and payload is None:return None
            raise ProviderError('邮箱服务商返回 HTTP '+str(e.code)+'；请在服务商后台核对，不自动重复创建') from None
        except (urllib.error.URLError,TimeoutError,ValueError):raise ProviderError('邮箱服务商结果不确定，请重新运行核对；脚本会先查询既有邮箱') from None
    def domain(self,domain):return self.request('domains/'+domain)
    def mailbox(self,domain,local):return self.request(f'domains/{domain}/mailboxes/{local}')
    def create(self,domain,local,name,recovery):
        return self.request(f'domains/{domain}/mailboxes',{'local_part':local,'name':name,'password_method':'invitation','password_recovery_email':recovery})

def run_batch(connection_factory,batch_id,provider,recovery,apply=False,delay=1.0,should_stop=None,on_progress=None):
    with connection_factory() as c:
        batch=c.execute('SELECT * FROM mailbox_batches WHERE id=?',(batch_id,)).fetchone()
        if not batch:raise ProviderError('找不到批次')
        rows=[dict(r) for r in c.execute('SELECT * FROM account_inventory WHERE batch_id=? ORDER BY id',(batch_id,))]
    pending=[r for r in rows if r['status']=='mailbox_pending']
    if not apply:return {'mode':'dry-run','batch_id':batch_id,'domain':batch['domain'],'pending':len(pending),'emails':[r['email'] for r in pending],'note':'尚未创建邮箱、发送邀请或注册 AI 平台账号'}
    d=provider.domain(batch['domain'])
    if not isinstance(d,dict) or not d.get('activated_at') or not d.get('can_receive'):raise ProviderError('域名未激活或不能收信，请先完成域名验证与 DNS 配置')
    forwarded=getattr(provider,'kind','')=='cloudflare'
    results=[]
    stopped=False
    for r in pending:
        if should_stop and should_stop():stopped=True;break
        with connection_factory() as c:
            live=c.execute("SELECT status,version FROM account_inventory WHERE id=?",(r['id'],)).fetchone()
        if not live or live['status']!='mailbox_pending' or live['version']!=r['version']:
            results.append({'id':r['id'],'status':'needs_review','error':'本地账号状态已变化，未调用创建接口'});break
        local=r['email'].split('@')[0];marker='Chenglu '+r['id']
        try:
            # 名称标记用于处理请求超时后的核对。既有非本批次邮箱不会接管、改密码或覆盖。
            if forwarded:response=provider.ensure_address(batch['domain'],local,marker)
            else:
                response=provider.mailbox(batch['domain'],local)
                if response and response.get('name')!=marker:raise ProviderError('邮箱已存在且不属于本批次，未接管')
                if not response:response=provider.create(batch['domain'],local,marker,recovery)
            if not isinstance(response,dict) or response.get('address','').lower()!=r['email'] or response.get('name')!=marker:raise ProviderError('服务商回执与目标邮箱不匹配，请人工核对')
            with connection_factory() as c:
                c.execute('BEGIN IMMEDIATE')
                current=c.execute('SELECT * FROM account_inventory WHERE id=?',(r['id'],)).fetchone()
                if current['status']!='mailbox_pending' or current['version']!=r['version']:raise ProviderError('本地记录已变化，外部创建结果保留，需核对后登记')
                evidence='Cloudflare 已确认 Catch-all 转发覆盖此地址；不是独立邮箱，待实际收信和平台注册验收' if forwarded else 'Migadu API 已确认邮箱存在；邀请已交服务商处理，尚未验证实际收信或开通 AI 平台'
                c.execute("UPDATE account_inventory SET status='platform_pending',provider_reference=?,evidence=?,version=version+1 WHERE id=?",(r['email'],evidence,r['id']))
                c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(r['id'],'mailbox_created',evidence,app.now()))
            results.append({'id':r['id'],'status':'mailbox_created'})
            if on_progress:on_progress(results)
        except (ProviderError,RoutingError) as e:
            with connection_factory() as c:c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(r['id'],'mailbox_error',str(e),app.now()))
            results.append({'id':r['id'],'status':'needs_review','error':str(e)})
            # 遇到限流、鉴权失败或不确定结果立即停止，避免扩散；再次运行先查询真实结果。
            break
        if delay:time.sleep(delay)
    return {'mode':'apply','batch_id':batch_id,'results':results,'stopped':stopped,'note':'仅处理域名邮箱；AI 平台账号和订阅未创建'}

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--batch',required=True);p.add_argument('--apply',action='store_true');p.add_argument('--recovery-email');p.add_argument('--send-invitations',action='store_true',help='明确允许向 recovery-email 发送邮箱设密邀请');args=p.parse_args()
    if not re.fullmatch('B[a-f0-9]{20}',args.batch):p.error('批次编号不正确')
    app.initialize()
    provider=None
    if args.apply:
        conf=integration_config.load().get('mail',{})
        if conf.get('provider')=='cloudflare':
            from mailbox_jobs import configuration
            from cloudflare_mail import Cloudflare
            section,key=configuration();provider=Cloudflare(section,key)
        else:
            args.recovery_email=args.recovery_email or conf.get('recovery_email','')
            if not args.send_invitations or not args.recovery_email or not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',args.recovery_email):p.error('实际创建需要 --recovery-email 和 --send-invitations；请先确认邮箱服务额度与邀请收件人')
            user=os.environ.get('MIGADU_USER') or conf.get('user') or input('Migadu 管理账号邮箱：').strip()
            key=os.environ.get('MIGADU_API_KEY') or (integration_config.secret(conf['api_key_file']) if conf.get('api_key_file') else getpass.getpass('Migadu API Key（不回显、不保存）：'))
            if not user or not key:p.error('缺少服务商身份信息')
            provider=Migadu(user,key)
    try:result=run_batch(app.connect,args.batch,provider,args.recovery_email,args.apply)
    except (ProviderError,RoutingError) as e:raise SystemExit(str(e))
    print(json.dumps(result,ensure_ascii=False,indent=2))
if __name__=='__main__':main()
