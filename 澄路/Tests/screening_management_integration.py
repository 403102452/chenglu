"""Actual curl + TLS through an authenticated loopback proxy; no public requests."""
import base64,datetime,ipaddress,json,os,socketserver,ssl,subprocess,tempfile,threading,time,uuid
from pathlib import Path
from cryptography import x509
from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives import hashes,serialization
from cryptography.hazmat.primitives.asymmetric import rsa,ed25519
ROOT=Path(__file__).resolve().parents[1]
checks=[]
def check(name,value):
    assert value,name
    checks.append(name);print('PASS',name,flush=True)
class Proxy(socketserver.BaseRequestHandler):
    def handle(self):
        s=self.request;s.settimeout(5)
        try:
            raw=b''
            while b'\r\n\r\n' not in raw:raw+=s.recv(1024)
            self.server.connects.append(raw)
            assert raw.startswith(b'CONNECT authority.invalid:443 HTTP/1.1\r\n')
            assert b'Authorization: Bearer' not in raw
            assert b'Proxy-Authorization: Basic '+base64.b64encode(b'scan:11111111-1111-1111-1111-111111111111') in raw
            s.sendall(b'HTTP/1.1 200 Connection established\r\n\r\n')
            with self.server.tls.wrap_socket(s,server_side=True) as t:
                raw=b''
                while b'\r\n\r\n' not in raw:raw+=t.recv(1024)
                header,body=raw.split(b'\r\n\r\n',1)
                size=int(next(x.split(b':',1)[1] for x in header.split(b'\r\n') if x.lower().startswith(b'content-length:')))
                while len(body)<size:body+=t.recv(1024)
                self.server.requests.append((header,json.loads(body)))
                if self.server.mode=='redirect':
                    t.sendall(b'HTTP/1.1 302 Found\r\nLocation: https://elsewhere.invalid/steal\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');return
                if self.server.mode=='held':time.sleep(2)
                payload=dict(self.server.payload)
                if self.server.mode=='wrong-ip':payload['ip']='1.1.1.1'
                if self.server.mode=='wrong-report':payload['reportId']=str(uuid.uuid4())
                if self.server.mode=='wrong-device':payload['deviceId']=str(uuid.uuid4())
                if self.server.mode=='expired':payload['expiresAt']=payload['issuedAt']-1
                if self.server.mode=='excluded':payload['verdict']='excluded'
                raw=json.dumps(payload,separators=(',',':')).encode()
                sig=self.server.signer.sign(raw)
                if self.server.mode=='tampered':sig=b'x'*64
                envelope={'payload':base64.b64encode(raw).decode(),'signature':base64.b64encode(sig).decode(),'keyId':'fixture'}
                response=json.dumps({'data':envelope}).encode()
                t.sendall(f'HTTP/1.1 200 OK\r\nContent-Length: {len(response)}\r\nConnection: close\r\n\r\n'.encode()+response)
        except (OSError,AssertionError,ssl.SSLError):pass
class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address=True;daemon_threads=True
with tempfile.TemporaryDirectory(prefix='chenglu-screening-management-') as temp:
    folder=Path(temp);key=rsa.generate_private_key(65537,2048);name=x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,'authority.invalid')]);now=datetime.datetime.utcnow()
    cert=x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key()).serial_number(x509.random_serial_number()).not_valid_before(now-datetime.timedelta(minutes=5)).not_valid_after(now+datetime.timedelta(days=1)).add_extension(x509.SubjectAlternativeName([x509.DNSName('authority.invalid')]),False).add_extension(x509.BasicConstraints(ca=True,path_length=None),True).sign(key,hashes.SHA256())
    certfile=folder/'cert.pem';keyfile=folder/'key.pem';certfile.write_bytes(cert.public_bytes(serialization.Encoding.PEM));keyfile.write_bytes(key.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()));keyfile.chmod(0o600)
    tls=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);tls.load_cert_chain(str(certfile),str(keyfile))
    srv=Server(('127.0.0.1',0),Proxy);srv.tls=tls;srv.connects=[];srv.requests=[];srv.signer=ed25519.Ed25519PrivateKey.generate()
    threading.Thread(target=srv.serve_forever,daemon=True).start()
    device=str(uuid.uuid4());report=str(uuid.uuid4());token='isolated_device_token_'+'a'*32;stamp=int(time.time()*1000)
    srv.payload={'schema':1,'topic':'claude-screening','id':str(uuid.uuid4()),'deviceId':device,'reportId':report,'sourceDigest':'a'*64,'ip':'8.8.8.8','verdict':'passed','reason':'isolated evidence','evidenceMode':'fixture','issuedAt':stamp,'expiresAt':stamp+86400000}
    context={'origin':'https://authority.invalid','publicKeyPEM':srv.signer.public_key().public_bytes(serialization.Encoding.PEM,serialization.PublicFormat.SubjectPublicKeyInfo).decode(),'deviceID':device,'deviceToken':token}
    input={'context':context,'port':srv.server_address[1],'report':{'id':report,'schema':1,'profileID':str(uuid.uuid4()),'sourceDigest':'a'*64,'target':'claude','measuredAt':0,'results':[]}}
    (folder/'input.json').write_text(json.dumps(input));(folder/'input.json').chmod(0o600)
    env=dict(os.environ,CURL_CA_BUNDLE=str(certfile),NO_PROXY='*',HTTPS_PROXY='http://127.0.0.1:1')
    try:
        for mode in ['passed','tampered','wrong-ip','wrong-report','wrong-device','expired','excluded','redirect']:
            srv.mode=mode
            result=subprocess.run([str(ROOT/'.build/screening-management-tests'),temp],env=env,capture_output=True,text=True,timeout=20)
            expected=mode if mode in ('passed','excluded') else 'rejected'
            check('real proxy TLS reputation '+mode,result.returncode==0 and result.stdout.strip()==expected)
            check('private credential files removed after '+mode,not list(folder.glob('reputation-*')))
        check('all queries use authenticated CONNECT with no direct DNS',len(srv.connects)==8 and len(srv.requests)==8)
        check('fixed path and minimal payload only',all(h.startswith(b'POST /api/client/device/screening-reputation HTTP/1.1') and set(b)=={'ip','sourceDigest','reportId'} for h,b in srv.requests))
        check('bearer sent only inside encrypted request',all(('Authorization: Bearer '+token).encode() in h for h,_ in srv.requests))
        srv.mode='held';previous=len(srv.requests)
        child=subprocess.Popen([str(ROOT/'.build/screening-management-tests'),temp],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        try:
            deadline=time.monotonic()+4
            while len(srv.requests)==previous and time.monotonic()<deadline:time.sleep(0.02)
            private=list(folder.glob('reputation-*.curl'))
            check('inflight curl credentials have private file permissions',len(private)==1 and private[0].stat().st_mode&0o777==0o600)
            # Read arguments only for this test's own curl child, not other applications.
            pids=subprocess.check_output(['/usr/bin/pgrep','-P',str(child.pid)],text=True).split()
            argv=''.join(subprocess.check_output(['/bin/ps','-p',pid,'-o','command='],text=True) for pid in pids)
            check('device and proxy credentials absent from curl argv',bool(pids) and '--config' in argv and token not in argv and 'scan:' not in argv)
            out,err=child.communicate(timeout=8)
            check('held query completes and removes secret files',child.returncode==0 and out.strip()=='passed' and not list(folder.glob('reputation-*')))
        finally:
            if child.poll() is None:child.kill();child.communicate()
        # Proxy absence must not trigger a direct attempt at authority.invalid.
        srv.shutdown();srv.server_close()
        result=subprocess.run([str(ROOT/'.build/screening-management-tests'),temp],env=env,capture_output=True,text=True,timeout=20)
        check('dead proxy fails without a direct fallback',result.returncode==0 and result.stdout.strip()=='rejected')
        check('no secrets printed',token not in result.stdout+result.stderr)
    finally:srv.server_close()
(ROOT/'test-output/screening-management-integration.json').write_text(json.dumps({'checks':checks,'network':'loopback TLS fixture only','liveIPQS':False},indent=2)+'\n')
