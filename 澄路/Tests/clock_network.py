"""Read-only HTTPS time probe through an isolated local CONNECT relay.

No root, TLS interception, system proxy, DNS, PF, or clock mutation. This tests
production measurement transport; it does not prove privileged clock writes.
"""
import json
import os
from pathlib import Path
import select
import socket
import socketserver
import subprocess
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
assert os.getuid() != 0, 'Never run this test as root'
hosts = []
relay_errors = []
allowed = {'www.cloudflare.com:443', 'www.google.com:443'}

class Connect(socketserver.BaseRequestHandler):
    def handle(self):
        upstream = None
        try:
            self.request.settimeout(4)
            header = b''
            while b'\r\n\r\n' not in header:
                part = self.request.recv(4096)
                if not part or len(header) > 16384: return
                header += part
            line = header.split(b'\r\n', 1)[0].decode('ascii').split(' ')
            if len(line) != 3 or line[0] != 'CONNECT' or line[1] not in allowed:
                self.request.sendall(b'HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n'); return
            hosts.append(line[1])
            address = socket.getaddrinfo(line[1].split(':')[0], 443, socket.AF_INET, socket.SOCK_STREAM)[0][4]
            upstream = socket.create_connection(address, timeout=3)
            self.request.sendall(b'HTTP/1.1 200 Connection established\r\n\r\n')
            end = time.monotonic()+6
            while time.monotonic() < end:
                ready, _, _ = select.select([upstream, self.request], [], [], .25)
                for source in ready:
                    data = source.recv(16384)
                    if not data: return
                    (upstream if source is self.request else self.request).sendall(data)
        except (OSError, ValueError) as error:
            relay_errors.append(type(error).__name__)
            return
        finally:
            if upstream: upstream.close()

class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True

proxy_before = subprocess.check_output(['/usr/sbin/scutil', '--proxy'])
wall, monotonic = time.time(), time.monotonic()
with Server(('127.0.0.1', 0), Connect) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        result = subprocess.run([str(ROOT/'.build/clock-probe'), str(server.server_address[1])], capture_output=True, text=True, timeout=18)
        if result.returncode:
            failure = {'passed':0, 'status':'failed', 'attemptedHosts':hosts, 'relayErrors':relay_errors, 'message':result.stderr.strip(), 'systemClockChanged':abs((time.time()-wall)-(time.monotonic()-monotonic))>=1, 'systemProxyChanged':proxy_before != subprocess.check_output(['/usr/sbin/scutil', '--proxy'])}
            (ROOT/'test-output/clock-network.json').write_text(json.dumps(failure, ensure_ascii=False, indent=2))
            raise RuntimeError(result.stderr.strip() or 'time probe failed')
        reference = json.loads(result.stdout)
        assert set(hosts) == allowed and len(hosts) == 2
        assert set(reference['sources']) == {'cloudflare', 'google'}
        assert 0 <= reference['uncertainty'] <= 2.5
        assert abs((time.time()-wall)-(time.monotonic()-monotonic)) < 1
        assert proxy_before == subprocess.check_output(['/usr/sbin/scutil', '--proxy'])
        evidence = {'passed':3, 'sources':reference['sources'], 'offsetSeconds':reference['referenceAt']-reference['measuredAt'], 'uncertaintySeconds':reference['uncertainty'], 'systemClockChanged':False, 'systemProxyChanged':False}
        (ROOT/'test-output/clock-network.json').write_text(json.dumps(evidence, indent=2))
        print('PASS production clock measurement uses both fixed HTTPS sources via the explicit proxy')
        print('PASS independent time intervals agree within the accepted uncertainty')
        print('PASS measurement leaves system clock and proxy unchanged')
        print('3 HTTPS clock transport checks passed')
    finally:
        server.shutdown()
