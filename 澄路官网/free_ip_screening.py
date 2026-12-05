"""Free, local IP evidence. A clear feed is not a fraud score or a platform guarantee."""
import csv
import datetime
from urllib.parse import urlparse
import bisect
import hashlib
import io
import ipaddress
import json
import os
from pathlib import Path
import re
import tempfile
import threading
import time
import urllib.request
from email.utils import parsedate_to_datetime

POLICY = 'public-feeds-v1'
PROVIDER = 'Origin ASN + IPsum'
MAX_AGE = 72 * 3600
ASN_URL = 'https://github.com/sapics/ip-location-db/releases/download/latest/origin-asn-ipv4-num.csv'
FEED_URL = 'https://raw.githubusercontent.com/stamparm/ipsum/master/ipsum.txt'
MAX_FILE = 100 * 1024 * 1024
_lock = threading.RLock()
_cached = None
_update_lock = threading.Lock()
_last_error = None
_last_attempt = 0


def snapshot_path():
    return Path(os.environ.get('CHENGLU_FREE_IP_DATA', str(Path(os.environ.get('CHENGLU_DATA_DIR', Path(__file__).resolve().parent / '.data')) / 'free-ip' / 'snapshot.json')))


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if req.full_url == ASN_URL and urlparse(newurl).scheme == 'https' and urlparse(newurl).hostname == 'release-assets.githubusercontent.com':
            return super().redirect_request(req, fp, code, msg, headers, newurl)
        return None


def download(url):
    if url == ASN_URL:
        metadata, _ = download('https://api.github.com/repos/sapics/ip-location-db/releases/tags/latest')
        asset = next(a for a in json.loads(metadata)['assets'] if a['browser_download_url'] == ASN_URL)
        result, _ = fetch_bytes(url)
        if asset.get('digest') != 'sha256:' + hashlib.sha256(result).hexdigest():
            raise ValueError('公开发布摘要不匹配')
        stamp = datetime.datetime.fromisoformat(asset['updated_at'].replace('Z','+00:00'))
        from email.utils import format_datetime
        return result, format_datetime(stamp)
    return fetch_bytes(url)


def fetch_bytes(url):
    opener = urllib.request.build_opener(NoRedirect())
    start = time.monotonic()
    with opener.open(urllib.request.Request(url, headers={'User-Agent': 'Chenglu-Free-IP/1.0', 'Accept-Encoding': 'identity'}), timeout=20) as response:
        parts, size = [], 0
        while True:
            block = response.read(65536)
            if not block:
                break
            size += len(block)
            if size > 32 * 1024 * 1024 or time.monotonic() - start > 90:
                raise ValueError('数据下载超过限制')
            parts.append(block)
        return b''.join(parts), response.headers.get('Last-Modified')


def parse_sources(asn_bytes, feed_bytes, asn_date, stamp):
    if len(asn_bytes) > MAX_FILE:
        raise ValueError('归属数据库过大')
    rows, end = [], -1
    for fields in csv.reader(io.StringIO(asn_bytes.decode('utf-8')), strict=True):
        a, b, number, organization = fields
        a, b, number = int(a), int(b), int(number)
        if not (0 <= a <= b <= 0xffffffff and a > end and 0 <= number <= 0xffffffff and len(organization) <= 1024):
            raise ValueError('归属数据库格式无效')
        rows.append([a, b, number, 'None', organization]); end = b
    feed, published = {}, None
    for line in feed_bytes.decode('utf-8').splitlines():
        if line.startswith('# Last update: '):
            published = parsedate_to_datetime(line[15:]).timestamp()
        if not line or line.startswith('#'):
            continue
        ip, count = line.split()
        address = ipaddress.ip_address(ip)
        count = int(count)
        if not (address.version == 4 and 1 <= count <= 1000) or ip in feed:
            raise ValueError('风险名单格式无效')
        feed[ip] = count
    asn_stamp = parsedate_to_datetime(asn_date).timestamp()
    if len(rows) < 10000 or len(feed) < 1000:
        raise ValueError('数据量异常，保留原快照')
    if not all(0 <= stamp - t <= MAX_AGE for t in (asn_stamp, published or 0)):
        raise ValueError('来源数据过期或时间异常')
    return {'schema': 1, 'policyVersion': POLICY, 'generatedAt': stamp,
            'expiresAt': min(asn_stamp, published) + MAX_AGE,
            'sources': [{'name': 'Origin ASN', 'url': ASN_URL, 'license': 'PDDL-1.0', 'publishedAt': asn_stamp, 'sha256': hashlib.sha256(asn_bytes).hexdigest()},
                        {'name': 'IPsum', 'url': FEED_URL, 'license': 'Unlicense', 'publishedAt': published, 'sha256': hashlib.sha256(feed_bytes).hexdigest()}],
            'ranges': rows, 'blocklist': feed}


def validate(data):
    if not isinstance(data, dict): raise ValueError('快照格式无效')
    if data.get('schema') != 1 or data.get('policyVersion') != POLICY:
        raise ValueError('版本无效')
    if not all(type(data.get(k)) in (int, float) and 0 < data[k] < 1e12 for k in ('generatedAt', 'expiresAt')):
        raise ValueError('时间无效')
    sources = data.get('sources')
    if not isinstance(sources, list) or len(sources) != 2:
        raise ValueError('来源无效')
    for source, url in zip(sources, (ASN_URL, FEED_URL)):
        if not isinstance(source, dict): raise ValueError('来源格式无效')
        if source.get('url') != url or not re.fullmatch('[a-f0-9]{64}', source.get('sha256', '')) or type(source.get('publishedAt')) not in (int, float) or not 0 < source['publishedAt'] <= data['generatedAt']:
            raise ValueError('来源无效')
    if not data['generatedAt'] < data['expiresAt'] <= min(s['publishedAt'] for s in sources) + MAX_AGE:
        raise ValueError('有效期无效')
    rows = data.get('ranges'); feed = data.get('blocklist')
    if not isinstance(rows, list) or not rows or not isinstance(feed, dict) or not feed:
        raise ValueError('空数据')
    end = -1
    for row in rows:
        if not isinstance(row, list) or len(row) != 5:
            raise ValueError('范围无效')
        a, b, number, country, org = row
        if not all(type(v) is int for v in (a, b, number)) or not (end < a <= b <= 0xffffffff and 0 <= number <= 0xffffffff) or not isinstance(country, str) or not re.fullmatch(r'[A-Z]{2}|None', country) or not isinstance(org, str) or len(org) > 1024:
            raise ValueError('范围无效')
        end = b
    for ip, count in feed.items():
        if ipaddress.ip_address(ip).version != 4 or type(count) is not int or not 1 <= count <= 1000:
            raise ValueError('名单无效')
    return data


def save(data, path):
    validate(data)
    payload = json.dumps(data, ensure_ascii=False, separators=(',', ':'))
    envelope = json.dumps({'sha256': hashlib.sha256(payload.encode()).hexdigest(), 'payload': payload}, ensure_ascii=False, separators=(',', ':')).encode()
    if len(envelope) > MAX_FILE:
        raise ValueError('快照过大')
    path = Path(path); path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd, temp = tempfile.mkstemp(prefix='.snapshot-', dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(envelope); f.flush(); os.fsync(f.fileno())
        os.replace(temp, path)
    finally:
        if os.path.exists(temp): os.unlink(temp)


def load(path=None):
    global _cached
    path = Path(path or snapshot_path())
    with _lock:
        stat = path.stat()
        key = (str(path.resolve()), stat.st_ino, stat.st_size, stat.st_mtime_ns)
        if path.is_symlink(): raise ValueError('快照文件无效')
        if _cached and _cached[0] == key:
            return _cached[1], _cached[2]
        if path.is_symlink() or stat.st_size > MAX_FILE:
            raise ValueError('快照文件无效')
        with path.open('rb') as f: raw = f.read(MAX_FILE + 1)
        if len(raw) > MAX_FILE: raise ValueError('快照文件过大')
        envelope = json.loads(raw)
        if not isinstance(envelope, dict) or not isinstance(envelope.get('payload'), str): raise ValueError('快照封装无效')
        payload = envelope['payload']
        if hashlib.sha256(payload.encode()).hexdigest() != envelope['sha256']:
            raise ValueError('快照校验失败')
        data = validate(json.loads(payload))
        starts = [row[0] for row in data['ranges']]
        _cached = (key, data, starts)
        return data, starts


def lookup(ip, *, path=None, now=None):
    address = ipaddress.ip_address(ip)
    if address.version != 4 or not address.is_global:
        raise ValueError('需要公网 IPv4')
    stamp = time.time() if now is None else now
    base = {'provider': PROVIDER, 'policyVersion': POLICY, 'evidenceType': 'public-feed-screening', 'verdict': 'unknown', 'reason': '免费检测数据尚未就绪或校验失败，请稍后复检。'}
    try:
        data, starts = load(path)
        if not data['generatedAt'] <= stamp < data['expiresAt']:
            return base | {'reason': '免费检测数据已过期或时间异常，等待更新后复检。'}
        base |= {'dataUpdatedAt': data['generatedAt'] * 1000, 'dataExpiresAt': data['expiresAt'] * 1000,
                 'datasetId': data['sources'][0]['sha256'][:16] + data['sources'][1]['sha256'][:16],
                 'validUntil': min(stamp + 86400, data['expiresAt']) * 1000}
        count = data['blocklist'].get(ip, 0)
        base['listHits'] = count
        index = bisect.bisect_right(starts, int(address)) - 1
        row = data['ranges'][index] if index >= 0 else None
        if row and int(address) <= row[1] and row[2] > 0:
            # ASN registration country is NOT endpoint geolocation/timezone.
            base |= {'asn': row[2], 'organization': row[4]}
            if re.fullmatch('[A-Z]{2}', row[3]): base['asnCountry'] = row[3]
        if count >= 3:
            return base | {'verdict': 'excluded', 'reason': f'公开风险名单命中 {count} 个来源，当前规则排除此出口；可更新数据后复检。'}
        if count:
            return base | {'reason': f'公开风险名单命中 {count} 个来源，证据不足，暂待复检。'}
        if 'asn' not in base:
            return base | {'reason': '未命中公开风险名单，但缺少有效网络归属数据，暂待复检。'}
        return base | {'verdict': 'passed', 'reason': '免费基础筛查通过：有网络归属记录，未命中当前公开风险名单；不含商业风险评分，不保证 Claude 可用或账号安全。'}
    except (OSError, ValueError, KeyError, TypeError, OverflowError):
        return base


def status():
    result = {'provider': PROVIDER, 'policyVersion': POLICY, 'configured': False, 'lastAttempt': _last_attempt, 'lastError': _last_error}
    try:
        data, _ = load()
        result |= {'configured': data['generatedAt'] <= time.time() < data['expiresAt'], 'updatedAt': data['generatedAt'], 'expiresAt': data['expiresAt'], 'rangeCount': len(data['ranges']), 'listCount': len(data['blocklist']), 'sources': data['sources']}
    except (OSError, ValueError, KeyError, TypeError): pass
    return result


def refresh(*, path=None, fetch=download):
    global _last_error, _last_attempt
    if not _update_lock.acquire(blocking=False):
        return False
    try:
        _last_attempt = time.time()
        asn, modified = fetch(ASN_URL)
        feed, _ = fetch(FEED_URL)
        save(parse_sources(asn, feed, modified, time.time()), path or snapshot_path())
        _last_error = None
        return True
    except Exception:
        _last_error = '更新失败，保留上一份有效数据；过期后停止签发通过结果。'
        return False
    finally:
        _update_lock.release()


def start_worker():
    stop = threading.Event()
    def run():
        while not stop.is_set():
            state = status()
            if not state['configured'] or time.time() - state.get('updatedAt', 0) >= 6 * 3600:
                refresh()
            stop.wait(3600)
    thread = threading.Thread(target=run, name='free-ip-refresh', daemon=True)
    thread.start()
    return stop


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--refresh', action='store_true')
    parser.add_argument('--ip')
    args = parser.parse_args()
    ok = refresh() if args.refresh else True
    print(json.dumps(lookup(args.ip) if args.ip else status(), ensure_ascii=False, indent=2))
    raise SystemExit(0 if ok else 1)
