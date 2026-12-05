import base64, datetime, hashlib, json, os, ssl, subprocess, tempfile, threading, time, unittest, uuid
from pathlib import Path
from unittest.mock import patch
import test_client_authority as authority
import test_workflow as base
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from cryptography import x509
from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa

app = base.app
CLIENT_ROOT = Path(__file__).resolve().parents[2] / '澄路'

class ClientActivationReceipt(unittest.TestCase):
    setUpClass = classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass = classmethod(base.Workflow.tearDownClass.__func__)
    setUp = authority.ClientAuthority.setUp
    tearDown = authority.ClientAuthority.tearDown
    paid = authority.ClientAuthority.paid
    activate = authority.ClientAuthority.activate

    def decode(self, result):
        envelope = result['receipt']
        payload = base64.b64decode(envelope['payload'])
        serialization.load_pem_public_key(app.client_authority.public_key(app.DATA).encode()).verify(base64.b64decode(envelope['signature']), payload)
        return json.loads(payload)

    def test_receipt_binds_code_machine_request_and_token_without_exposing_code(self):
        _, license = self.paid()
        request, result = self.activate(license)
        receipt = self.decode(result)
        self.assertEqual(set(result), {'deviceId', 'deviceToken', 'receipt'})
        self.assertEqual(receipt['topic'], 'device-activation')
        self.assertEqual(receipt['mode'], 'website-managed')
        self.assertEqual(receipt['deviceId'], result['deviceId'])
        self.assertEqual(receipt['licenseId'], license['id'])
        self.assertEqual(receipt['installation'], request['installation'])
        self.assertEqual(receipt['requestKey'], request['requestKey'])
        self.assertEqual(receipt['tokenHash'], hashlib.sha256(result['deviceToken'].encode()).hexdigest())
        self.assertEqual(receipt['codeHash'], hashlib.sha256(request['code'].encode()).hexdigest())
        self.assertNotIn(request['code'], json.dumps(receipt))
        self.assertNotIn(result['deviceToken'], json.dumps(receipt))
        self.assertLessEqual(receipt['expiresAt'] - receipt['issuedAt'], 300000)

    def test_same_attempt_preserves_exact_signed_result_and_rejects_new_attempt(self):
        _, license = self.paid()
        request, result = self.activate(license)
        for _ in range(2):
            status, replay = base.Client(self.base).call('/api/client/activate', request)
            self.assertEqual(status, 200)
            self.assertEqual(replay['data'], result)
        status, _ = base.Client(self.base).call('/api/client/activate', dict(request, requestKey=str(uuid.uuid4())))
        self.assertEqual(status, 409)
        with app.connect() as c:
            self.assertEqual(c.execute('SELECT COUNT(*) FROM client_devices WHERE license_id=?', (license['id'],)).fetchone()[0], 1)

    def test_retry_cannot_deliver_revoked_device_or_refunded_order(self):
        order, license = self.paid()
        request, result = self.activate(license)
        with app.connect() as c: c.execute('UPDATE client_devices SET revoked=1 WHERE id=?', (result['deviceId'],))
        self.assertEqual(base.Client(self.base).call('/api/client/activate', request)[0], 403)
        with app.connect() as c:
            c.execute('UPDATE client_devices SET revoked=0 WHERE id=?', (result['deviceId'],))
            c.execute("UPDATE orders SET status='refund_requested' WHERE id=?", (order,))
        self.assertEqual(base.Client(self.base).call('/api/client/activate', request)[0], 403)

    def test_banned_customer_cannot_start_or_replay_activation(self):
        _, license = self.paid()
        request, _ = self.activate(license)
        with app.connect() as c:
            owner = c.execute('SELECT user_id FROM client_licenses WHERE id=?', (license['id'],)).fetchone()[0]
            c.execute('INSERT OR REPLACE INTO client_customer_status(user_id,banned) VALUES(?,1)', (owner,))
        try: self.assertEqual(base.Client(self.base).call('/api/client/activate', request)[0], 403)
        finally:
            with app.connect() as c: c.execute('DELETE FROM client_customer_status WHERE user_id=?', (owner,))

    def test_expired_retry_and_wrong_machine_are_not_reissued(self):
        _, license = self.paid()
        request, result = self.activate(license)
        self.assertEqual(base.Client(self.base).call('/api/client/activate', dict(request, installation='mac-'+'b'*64))[0], 409)
        with app.connect() as c: c.execute('UPDATE client_devices SET retry_until=? WHERE id=?', (int(time.time())-1, result['deviceId']))
        self.assertEqual(base.Client(self.base).call('/api/client/activate', request)[0], 409)

    def test_receipt_expiry_never_exceeds_license_and_browser_origin_is_denied(self):
        _, license = self.paid()
        end = int(time.time()) + 60
        with app.connect() as c: c.execute('UPDATE client_licenses SET expires=? WHERE id=?', (end, license['id']))
        request, result = self.activate(license)
        self.assertEqual(self.decode(result)['expiresAt'], end*1000)
        self.assertEqual(base.Client(self.base).call('/api/client/activate', request, {'Origin':'https://evil.invalid'})[0], 403)

    def test_native_curl_tls_to_real_local_backend_and_swift_signature_verifier(self):
        # All traffic terminates at loopback. No real license, mailbox, payment,
        # system keychain, privileged worker or host PF operation is used.
        probe = CLIENT_ROOT / '.build/website-activation-tests'
        self.assertTrue(probe.is_file(), 'Compile Tests/website_activation/main.swift before this integration test')
        order, license = self.paid()
        status, reveal = self.customer.call('/api/client/licenses/reveal', {'id':license['id'],'password':'Test-customer-93751'})
        self.assertEqual(status, 200)
        with tempfile.TemporaryDirectory(prefix='chenglu-activation-tls-') as temp:
            folder = Path(temp)
            key = rsa.generate_private_key(65537, 2048)
            name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'authority.invalid')])
            now = datetime.datetime.utcnow()
            cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
                .serial_number(x509.random_serial_number()).not_valid_before(now-datetime.timedelta(minutes=5))
                .not_valid_after(now+datetime.timedelta(days=1)).add_extension(x509.SubjectAlternativeName([x509.DNSName('authority.invalid')]),False)
                .add_extension(x509.BasicConstraints(ca=True,path_length=None),True).sign(key, hashes.SHA256()))
            (folder/'cert.pem').write_bytes(cert.public_bytes(serialization.Encoding.PEM))
            (folder/'key.pem').write_bytes(key.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()))
            tls=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);tls.load_cert_chain(str(folder/'cert.pem'),str(folder/'key.pem'))
            server=app.ThreadingHTTPServer(('127.0.0.1',0),app.Handler);server.allowed_hosts={'authority.invalid'}
            server.socket=tls.wrap_socket(server.socket,server_side=True)
            thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
            try:
                intent={'origin':'https://authority.invalid','publicKeyPEM':app.client_authority.public_key(app.DATA),
                    'code':reveal['code'],'installation':'mac-'+'c'*64,'requestKey':str(uuid.uuid4())}
                (folder/'input.json').write_text(json.dumps({'intent':intent,'address':'8.8.8.8','interface':'en0'}))
                subprocess.run([str(probe),temp],check=True,capture_output=True,timeout=5)
                for file in ['body.json','request.curl']:self.assertEqual((folder/file).stat().st_mode&0o777,0o600)
                self.assertNotIn(reveal['code'],(folder/'request.curl').read_text())
                args=['/usr/bin/curl','--disable','--config',str(folder/'request.curl'),'--connect-to',
                    f'authority.invalid:443:127.0.0.1:{server.server_address[1]}','--interface','if!lo0']
                env=dict(os.environ,CURL_CA_BUNDLE=str(folder/'cert.pem'),HTTPS_PROXY='http://127.0.0.1:1',NO_PROXY='')
                output=folder/'response.json';output.touch(mode=0o600)
                first=None
                for _ in range(2):
                    r=subprocess.run(args,env=env,capture_output=True,text=True,timeout=14);self.assertEqual(r.returncode,0,r.stderr)
                    value=json.loads(output.read_text())['data']
                    if first is None:first=value
                    else:self.assertEqual(value,first)
                    verification=subprocess.run([str(probe),temp],capture_output=True,text=True,timeout=5)
                    self.assertEqual(verification.returncode,0,verification.stderr);self.assertEqual(verification.stdout.strip(),'verified')
                    self.assertNotIn(reveal['code'],' '.join(args)+r.stdout+r.stderr)
                    self.assertNotIn(value['deviceToken'],' '.join(args)+r.stdout+r.stderr)
                with app.connect() as c:c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(order,))
                output.write_bytes(b'')
                r=subprocess.run(args,env=env,capture_output=True,text=True,timeout=14)
                self.assertEqual(r.returncode,22);self.assertEqual(output.read_bytes(),b'')
            finally:server.shutdown();server.server_close();thread.join(timeout=5)

    def test_native_idle_goes_to_authority_without_gateway_and_rejects_redirect_or_oversize(self):
        probe=CLIENT_ROOT/'.build/website-activation-tests'
        _, license=self.paid()
        status,reveal=self.customer.call('/api/client/licenses/reveal',{'id':license['id'],'password':'Test-customer-93751'})
        self.assertEqual(status,200)
        intent={'origin':self.base,'publicKeyPEM':app.client_authority.public_key(app.DATA),'code':reveal['code'],
                'installation':'mac-'+'d'*64,'requestKey':str(uuid.uuid4())}
        with tempfile.TemporaryDirectory(prefix='chenglu-native-idle-') as temp:
            folder=Path(temp)
            def run(value):
                (folder/'input.json').write_text(json.dumps(value))
                result=subprocess.run([str(probe),'--native-idle',temp],capture_output=True,text=True,timeout=16)
                self.assertEqual(result.returncode,0,result.stderr)
                self.assertNotIn(reveal['code'],result.stdout+result.stderr)
                return result.stdout.strip()
            self.assertEqual(run(intent),'verified')
            with app.connect() as c:self.assertEqual(c.execute('SELECT COUNT(*) FROM client_devices WHERE request_key=?',(intent['requestKey'],)).fetchone()[0],1)
            class Rejecting(BaseHTTPRequestHandler):
                def log_message(self,*args):pass
                def do_POST(self):
                    self.rfile.read(int(self.headers.get('Content-Length','0')))
                    self.server.requests.append(self.path)
                    if self.server.mode=='redirect':
                        self.send_response(307);self.send_header('Location','/must-not-follow');self.send_header('Content-Length','0');self.end_headers()
                    else:
                        self.send_response(200)
                        if self.server.mode=='known-size':self.send_header('Content-Length','17000')
                        self.end_headers()
                        try:self.wfile.write(b'x'*17000)
                        except OSError:pass
            server=ThreadingHTTPServer(('127.0.0.1',0),Rejecting);server.requests=[]
            thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
            try:
                bad=dict(intent,origin=f'http://127.0.0.1:{server.server_address[1]}')
                for mode in ['redirect','known-size','streaming-size']:
                    server.mode=mode;self.assertEqual(run(bad),'rejected')
                self.assertEqual(server.requests,['/api/client/activate']*3)
            finally:server.shutdown();server.server_close();thread.join(timeout=5)
