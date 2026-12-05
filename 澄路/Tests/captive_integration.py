"""Exercise captive DNS with real Mihomo on loopback, without TUN/PF/system DNS.

The production fixture is adapted only for unprivileged transport: random local
ports, loopback interface/upstream DNS, and disabled TUN. This does not prove
physical-interface blocking or the privileged service state machine.
"""
import json
import socket
import socketserver
import struct
import subprocess
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ENGINE = ROOT / 'Resources/mihomo'
passed = []
queries = []

def check(name, condition):
    assert condition, name
    passed.append(name)
    print('PASS', name, flush=True)

def port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]

class Resolver(socketserver.BaseRequestHandler):
    def handle(self):
        data, sock = self.request
        if len(data) < 17: return
        pos = 12
        parts = []
        while data[pos]:
            size = data[pos]; pos += 1
            parts.append(data[pos:pos+size].decode('ascii')); pos += size
        pos += 1
        kind = struct.unpack('!H', data[pos:pos+2])[0]
        name = '.'.join(parts)
        queries.append((name, kind))
        question = data[12:pos+4]
        answer = b''
        if kind == 1:
            answer = b'\xc0\x0c' + struct.pack('!HHIH', 1, 1, 1, 4) + socket.inet_aton('10.234.56.78')
        response = data[:2] + struct.pack('!HHHHH', 0x8180, 1, int(bool(answer)), 0, 0) + question + answer
        sock.sendto(response, self.client_address)

def ask(name, kind=1, timeout=2):
    question = b''.join(bytes([len(p)])+p.encode() for p in name.split('.')) + b'\0' + struct.pack('!HH', kind, 1)
    packet = struct.pack('!HHHHHH', 12345, 0x0100, 1, 0, 0, 0) + question
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(timeout); s.sendto(packet, ('127.0.0.1', dns_port))
        return s.recv(4096)

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def api(path, body=None):
    req = urllib.request.Request(f'http://127.0.0.1:{api_port}{path}',
        data=None if body is None else json.dumps(body).encode(),
        method='GET' if body is None else 'PUT',
        headers={'Authorization':'Bearer '+secret, 'Content-Type':'application/json'})
    with opener.open(req, timeout=3) as response: return response.read()

baseline = subprocess.check_output(['/usr/sbin/scutil', '--proxy'])
process = None
resolver = socketserver.UDPServer(('127.0.0.1', 0), Resolver)
threading.Thread(target=resolver.serve_forever, daemon=True).start()
mixed_port, api_port, dns_port, unused_node_port = port(), port(), port(), port()
secret = 'local-captive-integration-secret-123456789'
try:
    with tempfile.TemporaryDirectory(prefix='captive-', dir=ROOT/'test-output') as temp:
        temp = Path(temp)
        def fixture(name):
            config = json.loads((ROOT/'test-output/guard-fixture'/name).read_text())
            config['tun']['enable'] = False
            config['mixed-port'] = mixed_port
            config['external-controller'] = f'127.0.0.1:{api_port}'
            config['interface-name'] = 'lo0'
            config['secret'] = secret
            config['dns']['listen'] = f'127.0.0.1:{dns_port}'
            for node in config['proxies']:
                node['server'] = '127.0.0.1'; node['port'] = unused_node_port
            return config
        wifi = fixture('wifi.json')
        wifi['dns']['nameserver'] = [f'udp://127.0.0.1:{resolver.server_address[1]}#DIRECT']
        wifi_path, normal_path = temp/'wifi.json', temp/'normal.json'
        wifi_path.write_text(json.dumps(wifi)); normal_path.write_text(json.dumps(fixture('guard.json')))
        with (temp/'engine.log').open('wb') as log:
            process = subprocess.Popen([str(ENGINE), '-d', str(temp), '-f', str(wifi_path)], stdout=log, stderr=log)
            for _ in range(60):
                if process.poll() is not None: raise RuntimeError((temp/'engine.log').read_text())
                try: api('/version'); break
                except OSError: time.sleep(.1)
            else: raise TimeoutError('Mihomo readiness')
            answer = ask('portal.local')
            check('Captive resolver returns the actual local-network A answer', socket.inet_aton('10.234.56.78') in answer and ('portal.local', 1) in queries)
            answer6 = ask('portal.local', 28)
            check('Captive resolver still returns no IPv6 addresses', struct.unpack('!H', answer6[6:8])[0] == 0)
            api('/configs?force=true', {'path':str(normal_path)})
            try: restored = ask('restored.local', timeout=2)
            except socket.timeout: restored = b''
            check('Restoring full protection withdraws direct DNS use', not any(n == 'restored.local' for n, _ in queries) and socket.inet_aton('10.234.56.78') not in restored)
            check('Captive loopback test leaves system proxy unchanged', baseline == subprocess.check_output(['/usr/sbin/scutil', '--proxy']))
finally:
    if process and process.poll() is None:
        process.terminate()
        try: process.wait(timeout=5)
        except subprocess.TimeoutExpired: process.kill(); process.wait(timeout=5)
    resolver.shutdown(); resolver.server_close()
print(f'{len(passed)} captive loopback checks passed')
