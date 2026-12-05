"""Bounded IPQS lookup; unknown is never converted into a passing receipt."""
import hashlib,ipaddress,json,math,os,re,time,threading,urllib.request
from zoneinfo import ZoneInfo,ZoneInfoNotFoundError
import integration_config
import free_ip_screening
from operations import OpsError
_slots=threading.BoundedSemaphore(4)
_cache={};_lock=threading.Lock()
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):return None

def evaluate(raw,ip):
    unknown={'verdict':'unknown','reason':'信誉响应缺少必要字段，需要复检。'}
    if not isinstance(raw,dict) or raw.get('success') is not True or type(raw.get('fraud_score')) not in (int,float) or not 0<=raw['fraud_score']<=100:return unknown
    if not all(type(raw.get(k)) is bool for k in ('tor','active_tor','recent_abuse','bot_status','proxy','vpn')) or not isinstance(raw.get('country_code'),str) or not re.fullmatch(r'[A-Z]{2}',raw['country_code']) or not isinstance(raw.get('request_id'),str) or not 1<=len(raw['request_id'])<=150 or raw.get('IP',ip)!=ip:return unknown
    zone=raw.get('timezone');zone=zone if isinstance(zone,str) and len(zone)<=100 else None
    try:ZoneInfo(zone) if zone else None
    except (ZoneInfoNotFoundError,ValueError):zone=None
    bad=raw['fraud_score']>=75 or any(raw[k] for k in ('tor','active_tor','recent_abuse','bot_status'))
    stamp=int(time.time()*1000)
    return {'verdict':'excluded' if bad else 'passed','reason':'信誉风险信号不符合准入规则。' if bad else '符合当前信誉规则；不代表目标平台保证可用。','country':raw['country_code'],'timezone':zone,
            'provider':'ipqs','policyVersion':'ipqs-v1','evidenceType':'commercial-ip-reputation',
            'checkedAt':stamp,'validUntil':stamp+86400000,'fraudScore':raw['fraud_score'],
            'providerRequestDigest':hashlib.sha256(raw['request_id'].encode()).hexdigest()}

def receipt_evidence(value):
    """Do not let provider adapters overwrite signed identity or copy raw responses."""
    allowed={'verdict','reason','country','timezone','provider','policyVersion','evidenceType',
             'checkedAt','validUntil','fraudScore','providerRequestDigest','dataUpdatedAt',
             'dataExpiresAt','datasetId','listHits','asn','organization','asnCountry'}
    if not isinstance(value,dict) or value.get('verdict') not in ('passed','excluded','unknown'):
        return {'verdict':'unknown','reason':'信誉响应无效，需要复检。'}
    result={k:v for k,v in value.items() if k in allowed}
    # Adapters are server-owned, but malformed supplier fields must not produce
    # unbounded signatures, non-finite timestamps or JSON object surprises.
    numbers={'checkedAt','validUntil','fraudScore','dataUpdatedAt','dataExpiresAt','listHits','asn'}
    for key,item in result.items():
        if key=='timezone' and item is None:continue
        if key not in numbers and type(item) is str and len(item)<=1000 and not any(ord(c)<32 for c in item):continue
        if key in numbers and type(item) in (int,float) and 0<=item<=10**15 and math.isfinite(item):
            if key in ('listHits','asn') and type(item) is not int:break
            if key=='fraudScore' and item>100:break
            continue
        break
    else:
        return result
    return {'verdict':'unknown','reason':'信誉响应字段无效，需要复检。'}

def lookup(ip):
    try:address=ipaddress.ip_address(ip);valid=address.version==4 and address.is_global
    except ValueError:valid=False
    if not valid:raise OpsError('需要公网 IPv4')
    provider=os.environ.get('CHENGLU_IP_PROVIDER','free')
    if provider=='free':return free_ip_screening.lookup(ip)
    if provider!='ipqs':return {'verdict':'unknown','reason':'检测服务配置无效。'}
    file=os.environ.get('CHENGLU_IPQS_KEY_FILE','')
    if not file:return {'verdict':'unknown','reason':'尚未配置 IPQS 服务凭据，未进行真实查询。'}
    try:key=integration_config.secret(file)
    except integration_config.ConfigError:return {'verdict':'unknown','reason':'信誉服务凭据无法读取，请联系维护人员。'}
    if not isinstance(key,str) or not re.fullmatch(r'[A-Za-z0-9_-]{12,256}',key):return {'verdict':'unknown','reason':'信誉服务凭据格式不正确。'}
    cache_key=(key,ip)
    with _lock:
        cached=_cache.get(cache_key)
        if cached and cached[0]>time.monotonic():return cached[1]
    if not _slots.acquire(blocking=False):raise OpsError('信誉查询繁忙，请稍后重试',429)
    result={'verdict':'unknown','reason':'信誉服务暂不可用，请稍后重试。'}
    try:
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
        url='https://ipqualityscore.com/api/json/ip/'+key+'/'+ip+'?strictness=1&allow_public_access_points=true&lighter_penalties=true'
        with opener.open(urllib.request.Request(url,headers={'Accept':'application/json'}),timeout=5) as response:
            raw=response.read(32769)
            if len(raw)<=32768:result=evaluate(json.loads(raw),ip)
    except Exception:pass
    finally:_slots.release()
    with _lock:
        if len(_cache)>=512:_cache.clear()
        _cache[cache_key]=(time.monotonic()+(30 if result['verdict']=='unknown' else 300),result)
    return result
