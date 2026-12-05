"""Actual bundled core + production rules; loopback only, no privileged networking."""
import http.server
import json
import socket
import socketserver
import struct
import subprocess
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
checks = []

def check(name, condition):
    assert condition, name
    checks.append(name)
    print('PASS', name, flush=True)

def read_n(sock, count):
    data = b''
    while len(data) < count:
        part = sock.recv(count - len(data))
        if not part:
            raise ConnectionError('short request')
        data += part
    return data

class Direct(http.server.BaseHTTPRequestHandler):
    hits = 0
    def do_GET(self):
        Direct.hits += 1
        body = b'UNEXPECTED-DIRECT'
        self.send_response(200)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *_):
        pass

class Socks(socketserver.BaseRequestHandler):
    def handle(self):
        sock = self.request
        sock.settimeout(4)
        try:
            version, count = read_n(sock, 2)
            assert version == 5
            read_n(sock, count)
            sock.sendall(b'\x05\x00')
            version, command, _, kind = read_n(sock, 4)
            assert version == 5 and command == 1
            if kind == 1:
                host = socket.inet_ntop(socket.AF_INET, read_n(sock, 4))
            elif kind == 3:
                host = read_n(sock, read_n(sock, 1)[0]).decode()
            elif kind == 4:
                host = socket.inet_ntop(socket.AF_INET6, read_n(sock, 16))
            else:
                raise AssertionError('address type')
            port = struct.unpack('!H', read_n(sock, 2))[0]
            self.server.destinations.append((host, port))
            if self.server.fail:
                sock.sendall(b'\x05\x05\x00\x01' + b'\x00' * 6)
                return
            sock.sendall(b'\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00')
            request = b''
            while b'\r\n\r\n' not in request:
                chunk = sock.recv(4096)
                if not chunk or len(request) > 8192:
                    return
                request += chunk
            body = b'FIXED-EXIT-FIXTURE'
            sock.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: ' + str(len(body)).encode() + b'\r\nConnection: close\r\n\r\n' + body)
        except (OSError, AssertionError, ConnectionError):
            pass

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

def port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]

direct = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Direct)
proxy = Server(('127.0.0.1', 0), Socks)
proxy.fail = False
proxy.destinations = []
before = subprocess.check_output(['/usr/sbin/scutil', '--proxy'])
for server in (direct, proxy):
    threading.Thread(target=server.serve_forever, daemon=True).start()
process = None
try:
    with tempfile.TemporaryDirectory(prefix='chenglu-global-egress-') as folder:
        config_path = Path(folder) / 'config.json'
        mixed, controller = port(), port()
        while controller == mixed:
            controller = port()
        subprocess.run([str(ROOT / '.build/global-egress-probe'), str(proxy.server_address[1]), str(mixed), str(controller), str(config_path)], check=True)
        config = json.loads(config_path.read_text())
        check('production protected rules have no site or process split', not any(x.startswith(('DOMAIN', 'PROCESS', 'GEO')) for x in config['rules']))
        check('production protected rules have no DIRECT when LAN disabled', not any('DIRECT' in x for x in config['rules']))
        check('production DNS is explicitly pinned to proxy', all('#' in x and 'DIRECT' not in x for x in config['dns']['nameserver']))
        check('production TUN and IPv6 policy remain enabled for protection', config['tun']['enable'] and config['ipv6'] is False and config['rules'][0] == 'IP-CIDR6,::/0,REJECT,no-resolve')
        # Only replace host integration, never the routing rules or groups.
        config['tun'] = {'enable': False}
        config['dns'] = {'enable': False}
        config.pop('interface-name')
        config_path.write_text(json.dumps(config))
        process = subprocess.Popen([str(ROOT / 'Resources/mihomo'), '-d', folder, '-f', str(config_path)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        ready = False
        for _ in range(50):
            if process.poll() is not None:
                break
            try:
                with socket.create_connection(('127.0.0.1', mixed), timeout=.1):
                    ready = True
                    break
            except OSError:
                time.sleep(.1)
        check('actual bundled core starts with production routing policy', ready)
        def request(url):
            return subprocess.run(['/usr/bin/curl', '--disable', '--silent', '--show-error', '--max-time', '4', '--noproxy', '', '--proxy', f'http://127.0.0.1:{mixed}', url], capture_output=True, text=True, timeout=6)
        for host in ('claude.ai', 'example.invalid', '203.0.113.19', '127.0.0.1'):
            response = request(f'http://{host}:{direct.server_port}/fixture')
            check(f'{host} reaches only selected proxy', response.returncode == 0 and response.stdout == 'FIXED-EXIT-FIXTURE' and (host, direct.server_port) in proxy.destinations)
        proxy.fail = True
        response = request(f'http://127.0.0.1:{direct.server_port}/must-not-direct')
        check('failed selected proxy cannot fall back to reachable direct target', response.stdout != 'UNEXPECTED-DIRECT' and response.stdout != 'FIXED-EXIT-FIXTURE' and Direct.hits == 0)
        proxy.fail = False
        count = len(proxy.destinations)
        response = request(f'http://[2001:db8::1]:{direct.server_port}/blocked')
        check('IPv6 literal is rejected before selected proxy', response.stdout != 'FIXED-EXIT-FIXTURE' and len(proxy.destinations) == count)
        check('no test request reached direct listener', Direct.hits == 0)
        check('system proxies were not modified', subprocess.check_output(['/usr/sbin/scutil', '--proxy']) == before)
finally:
    if process is not None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)
    for server in (direct, proxy):
        server.shutdown()
        server.server_close()

(ROOT / 'test-output/global-egress-integration.json').write_text(json.dumps({'checks': checks, 'count': len(checks), 'actualCore': True, 'routingPolicy': 'production GuardConfig', 'allNetworkDestinations': 'loopback', 'tunAndDNSListenersDisabledForFixture': True, 'systemPFAndIPv6LeakTested': False}, ensure_ascii=False, indent=2) + '\n')
print(f'{len(checks)} global egress checks passed')
