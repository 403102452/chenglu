"""Read-only verification of Cloudflare catch-all routing; never changes DNS."""
import json,re,time,urllib.request,urllib.error

class RoutingError(Exception):pass

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,req,fp,code,msg,headers,newurl):return None

class Cloudflare:
    kind='cloudflare'
    def __init__(self,section,key,timeout=30):
        self.section=section;self.key=key;self.rules=[];self.checked_domain=None
        self.deadline=time.monotonic()+timeout
        if not re.fullmatch(r'[a-f0-9]{32}',section.get('zone_id','')):raise RoutingError('Cloudflare Zone ID 格式不正确')
        self.base='zones/'+section['zone_id'];self.opener=urllib.request.build_opener(NoRedirect())
    def request(self,path):
        remaining=self.deadline-time.monotonic()
        if remaining<=0:raise RoutingError('Cloudflare 检查超时，请稍后重试')
        req=urllib.request.Request('https://api.cloudflare.com/client/v4/'+path,headers={'Authorization':'Bearer '+self.key,'Accept':'application/json'})
        try:
            with self.opener.open(req,timeout=min(15,remaining)) as r:
                raw=r.read(1048577)
                if len(raw)>1048576:raise RoutingError('Cloudflare 回执过大，未确认地址')
                value=json.loads(raw)
            if not isinstance(value,dict) or value.get('success') is not True or 'result' not in value:raise RoutingError('Cloudflare 未确认查询成功，请核对令牌权限')
            return value
        except urllib.error.HTTPError as e:raise RoutingError('Cloudflare 查询返回 HTTP '+str(e.code)+'，请核对接入权限') from None
        except (urllib.error.URLError,TimeoutError,ValueError):raise RoutingError('Cloudflare 查询未完成，没有将地址标记为可用') from None
    def pages(self,path):
        out=[]
        for page in range(1,21):
            value=self.request(path+'?per_page=50&page='+str(page));rows=value['result']
            if not isinstance(rows,list):raise RoutingError('Cloudflare 列表回执格式不正确')
            out.extend(rows)
            info=value.get('result_info') or {}
            if page>=info.get('total_pages',1) and len(rows)<50:return out
            if 'total_pages' in info and page>=info['total_pages']:return out
        raise RoutingError('路由规则过多，请分域名管理后再核对')
    def forwards(self,rule):
        actions=rule.get('actions',[])
        return rule.get('enabled') is True and len(actions)==1 and actions[0].get('type')=='forward' and [str(x).lower() for x in actions[0].get('value',[])]==[self.section['forward_to'].lower()]
    def domain(self,domain):
        self.checked_domain=None
        zone=self.request(self.base)['result']
        if zone.get('name')!=domain or zone.get('status')!='active':raise RoutingError('域名尚未在 Cloudflare 激活，或与 Zone ID 不匹配')
        routing=self.request(self.base+'/email/routing')['result']
        if routing.get('enabled') is not True or routing.get('status','ready')!='ready':raise RoutingError('Cloudflare Email Routing 尚未启用或 DNS 状态未就绪')
        catch=self.request(self.base+'/email/routing/rules/catch_all')['result']
        if not self.forwards(catch):raise RoutingError('Catch-all 未启用，或转发目标与配置不一致')
        account=zone.get('account',{}).get('id','')
        if not re.fullmatch('[a-f0-9]{32}',account):raise RoutingError('Cloudflare 账户回执不正确')
        destinations=self.pages('accounts/'+account+'/email/routing/addresses')
        if not any(x.get('email','').lower()==self.section['forward_to'].lower() and x.get('verified') for x in destinations):raise RoutingError('转发目标邮箱尚未验证')
        self.rules=self.pages(self.base+'/email/routing/rules');self.checked_domain=domain
        return {'activated_at':True,'can_receive':True}
    def ensure_address(self,domain,local,marker):
        if self.checked_domain!=domain:raise RoutingError('请先核对域名路由')
        address=local+'@'+domain
        for rule in self.rules:
            if rule.get('enabled') is not True:continue
            matchers=rule.get('matchers',[])
            if not matchers or any(m.get('type') not in ('literal','all') for m in matchers):raise RoutingError('存在无法识别的路由规则，请在 Cloudflare 核对')
            matches=any(m.get('type')=='all' or (m.get('field')=='to' and m.get('value','').lower()==address) for m in matchers)
            if matches and not self.forwards(rule):raise RoutingError('此地址存在不同转发、丢弃或 Worker 规则，未覆盖现有规则')
        return {'address':address,'name':marker}
