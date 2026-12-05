"""Real scanner + bundled Mihomo/watch helper; all destinations are loopback fixtures."""
import http.server
import json
import select
import socketserver
import struct
import subprocess
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
checks = []
probe_lock = threading.Lock()
active_probes = 0
peak_probes = 0
def check(name, value):
    assert value, name
    checks.append(name)
    print('PASS', name, flush=True)
def read_n(sock, n):
    out = b''
    while len(out) < n:
        part = sock.recv(n-len(out))
        if not part: raise ConnectionError()
        out += part
    return out
class Direct(http.server.BaseHTTPRequestHandler):
    hits = 0
    def do_GET(self):
        Direct.hits += 1
        self.send_response(500);self.end_headers()
    do_HEAD = do_GET
    def log_message(self, *_): pass
class Socks(socketserver.BaseRequestHandler):
    def handle(self):
        global active_probes, peak_probes
        s = self.request;s.settimeout(12)
        try:
            ver, length = read_n(s,2);assert ver == 5
            read_n(s,length);s.sendall(b'\x05\x00')
            ver, cmd, _, kind = read_n(s,4)
            if kind == 1: host = '.'.join(str(x) for x in read_n(s,4))
            elif kind == 3: host = read_n(s,read_n(s,1)[0]).decode()
            else: return
            port = struct.unpack('!H',read_n(s,2))[0]
            assert cmd == 1 and host == '127.0.0.1' and port == direct.server_port
            self.server.connections += 1
            if self.server.mode == 'dead': s.sendall(b'\x05\x05\x00\x01'+b'\x00'*6);return
            s.sendall(b'\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00')
            request = b''
            while b'\r\n\r\n' not in request:
                request += s.recv(4096)
                if len(request)>8192: return
            path = request.split(b' ',2)[1].decode()
            if self.server.mode == 'slow': time.sleep(5)
            if self.server.mode == 'concurrent':
                with probe_lock:
                    active_probes += 1; peak_probes = max(peak_probes, active_probes)
                time.sleep(0.2)
                with probe_lock: active_probes -= 1
            ip = '1.1.1.1' if self.server.mode == 'unstable' and path.endswith('/ipify') else '8.8.8.8'
            status = 403 if self.server.mode == 'restricted' else 200
            body = (ip if path.endswith('/ipify') else 'ip='+ip+'\nloc=US\n').encode()
            if request.startswith(b'HEAD '): body=b''
            extra = ('X-Large: '+'x'*12000+'\r\n') if path.endswith('/target') else ''
            if self.server.mode == 'restricted': extra += 'cf-mitigated: challenge\r\n'
            s.sendall(f'HTTP/1.1 {status} Fixture\r\n{extra}Content-Length: {len(body)}\r\nConnection: close\r\n\r\n'.encode()+body)
        except (OSError,AssertionError,ConnectionError): pass
class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
direct = http.server.ThreadingHTTPServer(('127.0.0.1',0),Direct)
threading.Thread(target=direct.serve_forever,daemon=True).start()
servers=[]
def server(mode):
    s=Server(('127.0.0.1',0),Socks);s.mode=mode;s.connections=0
    threading.Thread(target=s.serve_forever,daemon=True).start();servers.append(s);return s
before=subprocess.check_output(['/usr/sbin/scutil','--proxy'])
try:
    with tempfile.TemporaryDirectory(prefix='chenglu-screening-') as folder:
        temp=Path(folder);runtime=temp/'runtime';runtime.mkdir()
        modes=['good','dead','unstable','restricted']
        nodes=[{'name':mode,'type':'socks5','server':'127.0.0.1','port':server(mode).server_address[1]} for mode in modes]
        nodes.append({'name':'unsafe','type':'http','server':'127.0.0.1','port':1,'tls':True,'skip-cert-verify':True})
        source=temp/'provider.json';source.write_text(json.dumps({'proxies':nodes}));output=temp/'report.json'
        args=[str(ROOT/'.build/node-screening-probe'),'--scan',str(source),str(ROOT/'Resources/mihomo'),str(ROOT/'dist/澄路.app/Contents/MacOS/ChengluHelper'),str(runtime),'http://127.0.0.1:'+str(direct.server_port),str(output)]
        subprocess.run(args,check=True,timeout=60,capture_output=True)
        report=json.loads(output.read_text());rows={r['name']:r for r in report['results']}
        check('parallel result preserves signed receipt report ID and original source digest',report['id'].lower()=='11111111-1111-1111-1111-111111111111' and report['sourceDigest']=='a'*64)
        check('large target response headers do not truncate status or challenge evidence',rows['good']['verdict']=='passed' and rows['good']['ipv4']=='8.8.8.8')
        check('dead proxy does not fall back to direct',rows['dead']['verdict']=='unknown' and Direct.hits==0)
        check('changing egress is isolated',rows['unstable']['verdict']=='excluded')
        check('target 403 remains unconfirmed, not a ban verdict',rows['restricted']['verdict']=='unknown' and rows['restricted']['httpStatus']==403)
        check('unsafe certificate configuration is excluded before probing',rows['unsafe']['verdict']=='excluded' and not rows['unsafe']['latencies'])
        check('each valid candidate receives separate probe traffic',all(s.connections>=4 for s in servers))
        check('temporary core configuration is removed after completion',not list(runtime.iterdir()))
        parallel_nodes=[{'name':'concurrent-'+str(i),'type':'socks5','server':'127.0.0.1','port':server('concurrent').server_address[1]} for i in range(9)]
        source.write_text(json.dumps({'proxies':parallel_nodes}));subprocess.run(args,check=True,timeout=60,capture_output=True)
        check('actual scanner runs concurrently with at most six probes',2<=peak_probes<=6 and all(r['verdict']=='passed' for r in json.loads(output.read_text())['results']))
        output.write_text(json.dumps(report))
        slow=server('slow');source.write_text(json.dumps({'proxies':[{'name':'slow','type':'socks5','server':'127.0.0.1','port':slow.server_address[1]}]}))
        args[1]='--cancel';start=time.monotonic();result=subprocess.run(args,check=True,timeout=12,capture_output=True,text=True)
        check('cancel returns without publishing partial results', 'Cancelled and cleaned up' in result.stdout and time.monotonic()-start<6 and json.loads(output.read_text())['id']==report['id'])
        processes=subprocess.check_output(['/bin/ps','-axo','command='],text=True)
        check('cancel reaps owned probe core and removes its configuration',folder not in processes and not list(runtime.iterdir()))
        check('scanner leaves system proxy settings unchanged',subprocess.check_output(['/usr/sbin/scutil','--proxy'])==before)
finally:
    direct.shutdown();direct.server_close()
    for s in servers:s.shutdown();s.server_close()
(ROOT/'test-output/node-screening-integration.json').write_text(json.dumps({'checks':checks,'count':len(checks),'allNetworkDestinations':'loopback','realPublicNodesTested':False},indent=2)+'\n')
print(str(len(checks))+' screening integration checks passed')
