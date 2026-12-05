"""All traffic stays on loopback. Never writes system proxy/DNS/routes/firewall."""
import contextlib
import http.server
import json
import os
from pathlib import Path
import select
import signal
import socket
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
ENGINE = ROOT / 'dist/澄路.app/Contents/Resources/mihomo'
HELPER = ROOT / 'dist/澄路.app/Contents/MacOS/ChengluHelper'
TOKEN = 'chenglu-local-integration-test-secret'
passed = []

def check(name, condition):
    assert condition, name
    passed.append(name)
    print('PASS', name, flush=True)

def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]

class HTTP(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        data = b'chenglu-loopback-ok'
        self.send_response(200)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def log_message(self, *args): pass

def read_n(sock, n):
    data = b''
    while len(data) < n:
        part = sock.recv(n - len(data))
        if not part: raise ConnectionError()
        data += part
    return data

class Socks(socketserver.BaseRequestHandler):
    count = 0
    reject = False
    def handle(self):
        s = self.request
        s.settimeout(3)
        upstream = None
        try:
            version, n = read_n(s, 2)
            assert version == 5
            read_n(s, n); s.sendall(b'\x05\x00')
            version, command, reserved, kind = read_n(s, 4)
            if kind == 1: host = socket.inet_ntoa(read_n(s, 4))
            elif kind == 3: host = read_n(s, read_n(s, 1)[0]).decode()
            elif kind == 4: host = socket.inet_ntop(socket.AF_INET6, read_n(s, 16))
            else: return
            port = struct.unpack('!H', read_n(s, 2))[0]
            # Explicitly reject every non-loopback destination, including automatic health-checks.
            if Socks.reject or command != 1 or host not in ('127.0.0.1', 'localhost') or port != http_port:
                s.sendall(b'\x05\x05\x00\x01\x00\x00\x00\x00\x00\x00'); return
            upstream = socket.create_connection(('127.0.0.1', port), timeout=3)
            Socks.count += 1
            s.sendall(b'\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00')
            while True:
                ready, _, _ = select.select([s, upstream], [], [], 4)
                if not ready: break
                for src in ready:
                    data = src.recv(65536)
                    if not data: return
                    (upstream if src is s else s).sendall(data)
        except (OSError, ConnectionError, AssertionError): pass
        finally:
            if upstream: upstream.close()

class ThreadedTCP(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

httpd = http.server.ThreadingHTTPServer(('127.0.0.1', 0), HTTP)
http_port = httpd.server_port
socks = ThreadedTCP(('127.0.0.1', 0), Socks)
for server in (httpd, socks): threading.Thread(target=server.serve_forever, daemon=True).start()
mixed, api = free_port(), free_port()
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

def request(path, token=TOKEN):
    req = urllib.request.Request(f'http://127.0.0.1:{api}{path}')
    if token is not None: req.add_header('Authorization', 'Bearer ' + token)
    with opener.open(req, timeout=2) as response: return json.load(response)

def wait_ready(process=None):
    for _ in range(60):
        if process is not None and process.poll() is not None:
            detail = process.stdout.read().decode(errors='replace') if process.stdout else ''
            raise RuntimeError(f'engine exited ({process.returncode}): {detail}')
        try: return request('/version')
        except (OSError, ValueError): time.sleep(.1)
    raise TimeoutError('engine readiness')

engine = None
parent = None
try:
    with tempfile.TemporaryDirectory(prefix='integration-', dir=ROOT/'test-output') as temp:
        directory = Path(temp)
        subprocess.run([str(ROOT/'.build/core-tests'), '--fixture', temp, str(socks.server_address[1]), str(mixed), str(api)], check=True)
        before = subprocess.check_output(['/usr/sbin/scutil', '--proxy'])
        engine = subprocess.Popen([str(ENGINE), '-d', temp, '-f', str(directory/'config.json')], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        version = wait_ready(engine)
        check('真实 Mihomo 内核启动', 'version' in version)
        try:
            request('/version', token=None); authorized = False
        except urllib.error.HTTPError as e: authorized = e.code == 401
        check('控制 API 拒绝未认证请求', authorized)
        provider = request('/providers/proxies/user')
        check('从完整外部配置中读取实际节点', len(provider['proxies']) == 1)
        cfg = request('/configs')
        check('外部配置的 TUN 指令不生效', cfg.get('tun', {}).get('enable') is False)
        url = f'http://127.0.0.1:{http_port}/probe'
        command = ['/usr/bin/curl', '--silent', '--fail', '--max-time', '5', '--noproxy', '', '--proxy', f'http://127.0.0.1:{mixed}', url]
        result = subprocess.run(command, capture_output=True)
        check('HTTP 请求实际经过 SOCKS5 节点', result.returncode == 0 and result.stdout == b'chenglu-loopback-ok' and Socks.count > 0)
        totals = request('/connections')
        check('内核返回真实流量统计', totals.get('downloadTotal', 0) > 0)
        Socks.reject = True
        result = subprocess.run(command, capture_output=True)
        check('节点不可用时不回退 DIRECT', result.returncode != 0 and result.stdout != b'chenglu-loopback-ok')
        after = subprocess.check_output(['/usr/sbin/scutil', '--proxy'])
        check('测试没有修改系统代理', before == after)
        engine.terminate(); engine.wait(timeout=5); engine = None

        # Watchdog is attached to a disposable parent. Parent crash must stop only its engine.
        script = 'import subprocess,os,time,sys; p=subprocess.Popen([sys.argv[1],"watch",str(os.getpid()),sys.argv[2],sys.argv[3],sys.argv[4]],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL); print(p.pid,flush=True); time.sleep(60)'
        parent = subprocess.Popen([sys.executable, '-c', script, str(HELPER), str(ENGINE), temp, str(directory/'config.json')], stdout=subprocess.PIPE, text=True)
        watcher_pid = int(parent.stdout.readline().strip())
        wait_ready(parent)
        parent.terminate(); parent.wait(timeout=5); parent = None
        gone = False
        for _ in range(60):
            try: request('/version'); time.sleep(.1)
            except OSError: gone = True; break
        check('界面父进程退出后看护进程停止内核', gone)
        # Non-admin invocation cannot modify network preferences.
        guard = subprocess.run([str(HELPER), 'enable', str(os.getuid()), str(mixed)], capture_output=True)
        check('未授权辅助程序拒绝系统修改', guard.returncode != 0)
        resolver = subprocess.run([str(HELPER), 'bootstrap-resolve', 'example.test', 'en0'], capture_output=True)
        check('普通用户不能启动特权解析子进程', resolver.returncode != 0 and '系统服务'.encode() in resolver.stderr)
        quit_guard = subprocess.run([str(HELPER), 'quit-guard', str(os.getuid())], capture_output=True)
        check('普通用户不能跳过授权退出系统后台', quit_guard.returncode != 0 and '管理员授权'.encode() in quit_guard.stderr)
        check('辅助程序拒绝后系统代理未变', subprocess.check_output(['/usr/sbin/scutil', '--proxy']) == before)
finally:
    for process in (engine, parent):
        if process and process.poll() is None:
            process.terminate()
            with contextlib.suppress(subprocess.TimeoutExpired): process.wait(timeout=5)
    httpd.shutdown(); socks.shutdown(); httpd.server_close(); socks.server_close()

(ROOT/'test-output/integration-results.json').write_text(json.dumps({'passed': passed, 'count':len(passed), 'scope':'loopback only; no system mutations; no real subscription'}, ensure_ascii=False, indent=2))
print(f'\n{len(passed)} integration checks passed')
