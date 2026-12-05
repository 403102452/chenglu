"""Production curl config and signature verifier, with loopback-only TLS transport.

--connect-to and the lo0 override exist only in this fixture. Production accepts
neither and pins its validated public IPv4 to the physical interface.
"""
import base64, datetime, json, os, socketserver, ssl, subprocess, tempfile, threading, time, uuid
from pathlib import Path
from cryptography import x509
from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa, ed25519

ROOT = Path(__file__).resolve().parents[1]
PROBE = str(ROOT / '.build/website-bootstrap-tests')
checks = []
def check(name, value):
    assert value, name
    checks.append(name)
    print('PASS', name, flush=True)

class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            with self.server.tls.wrap_socket(self.request, server_side=True) as stream:
                stream.settimeout(12)
                raw = b''
                while b'\r\n\r\n' not in raw:
                    part = stream.recv(4096)
                    if not part: return
                    raw += part
                    if len(raw) > 8192: return
                self.server.requests.append(raw)
                mode = self.server.mode
                if mode == 'timeout': time.sleep(11)
                if mode == 'redirect':
                    stream.sendall(b'HTTP/1.1 302 Found\r\nLocation: https://elsewhere.invalid/steal\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
                    return
                if mode == 'forbidden':
                    stream.sendall(b'HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
                    return
                if mode == 'oversize':
                    stream.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 5000000\r\nConnection: close\r\n\r\n')
                    return
                payload = dict(self.server.payload)
                if mode == 'wrong-device': payload['deviceId'] = str(uuid.uuid4())
                if mode == 'rollback': payload['revision'] = 1
                if mode == 'expired': payload['expiresAt'] = payload['issuedAt'] - 1
                if mode == 'sandbox': payload['mode'] = 'local-sandbox'
                data = json.dumps(payload, separators=(',', ':')).encode()
                sig = self.server.signer.sign(data) if mode != 'forged' else b'x' * 64
                body = json.dumps({'data': {'payload': base64.b64encode(data).decode(),
                    'signature': base64.b64encode(sig).decode(), 'keyId': 'fixture'}}).encode()
                stream.sendall(f'HTTP/1.1 200 OK\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n'.encode() + body)
        except (OSError, ssl.SSLError): pass

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

with tempfile.TemporaryDirectory(prefix='chenglu-website-bootstrap-') as temp:
    folder = Path(temp)
    tlskey = rsa.generate_private_key(65537, 2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'authority.invalid')])
    now = datetime.datetime.utcnow()
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
        .public_key(tlskey.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(minutes=5)).not_valid_after(now + datetime.timedelta(days=1))
        .add_extension(x509.SubjectAlternativeName([x509.DNSName('authority.invalid')]), False)
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), True).sign(tlskey, hashes.SHA256()))
    certfile, keyfile = folder / 'cert.pem', folder / 'key.pem'
    certfile.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    keyfile.write_bytes(tlskey.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    keyfile.chmod(0o600)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(str(certfile), str(keyfile))
    server = Server(('127.0.0.1', 0), Handler)
    server.tls, server.requests, server.signer = tls, [], ed25519.Ed25519PrivateKey.generate()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    device, token = str(uuid.uuid4()), 'isolated_device_token_' + 'a' * 32
    stamp = int(time.time() * 1000)
    server.payload = {'schema': 1, 'mode': 'website-managed', 'deviceId': device,
        'licenseId': str(uuid.uuid4()), 'revision': 3, 'issuedAt': stamp,
        'expiresAt': stamp + 300000, 'exits': []}
    context = {'origin': 'https://authority.invalid', 'publicKeyPEM': server.signer.public_key().public_bytes(
        serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode(),
        'deviceID': device, 'deviceToken': token}
    request = {'context': context, 'address': '8.8.8.8', 'interface': 'en0'}
    (folder / 'request.json').write_text(json.dumps(request))
    (folder / 'request.json').chmod(0o600)
    subprocess.run([PROBE, temp], check=True, capture_output=True)
    cfg = folder / 'request.curl'
    check('bootstrap curl credential file private', cfg.stat().st_mode & 0o777 == 0o600)
    args = ['/usr/bin/curl', '--disable', '--config', str(cfg), '--connect-to',
            f'authority.invalid:443:127.0.0.1:{server.server_address[1]}', '--interface', 'if!lo0']
    check('bootstrap token absent from curl argv', token not in ' '.join(args))
    env = dict(os.environ, CURL_CA_BUNDLE=str(certfile), HTTPS_PROXY='http://127.0.0.1:1',
               ALL_PROXY='http://127.0.0.1:1', NO_PROXY='')
    try:
        for mode in ['valid', 'forged', 'wrong-device', 'rollback', 'expired', 'sandbox', 'redirect', 'forbidden', 'oversize', 'timeout']:
            server.mode = mode
            output = folder / 'response.json'
            output.unlink(missing_ok=True)
            started = time.monotonic()
            result = subprocess.run(args, env=env, capture_output=True, text=True, timeout=14)
            if mode in ['forbidden', 'oversize', 'timeout']:
                check('real TLS bootstrap fails closed: ' + mode, result.returncode != 0)
            else:
                validation = subprocess.run([PROBE, temp], capture_output=True, text=True, timeout=5)
                check('real TLS bootstrap signature gate: ' + mode,
                      result.returncode == 0 and validation.returncode == 0 and
                      validation.stdout.strip() == ('verified' if mode == 'valid' else 'rejected'))
            check('bootstrap output stays bounded: ' + mode, not output.exists() or output.stat().st_size <= 4 * 1024 * 1024 - 8192)
            check('bootstrap errors contain no credential: ' + mode, token not in result.stdout + result.stderr)
            if mode == 'timeout': check('bootstrap deadline bounded', 9 <= time.monotonic() - started < 13)
        check('exactly one HTTPS request per attempt; redirects not followed', len(server.requests) == 10)
        check('fixed config GET only; bearer inside TLS', all(
            r.startswith(b'GET /api/client/device/config HTTP/1.1\r\n') and
            ('Authorization: Bearer ' + token).encode() in r and b'Host: authority.invalid\r\n' in r
            for r in server.requests))
        # An untrusted authority certificate must fail before sending any token.
        server.mode = 'valid'
        untrusted = dict(env)
        untrusted.pop('CURL_CA_BUNDLE', None)
        result = subprocess.run(args, env=untrusted, capture_output=True, text=True, timeout=14)
        check('untrusted TLS authority rejected before bearer sent', result.returncode == 60 and len(server.requests) == 10)
        server.shutdown()
        server.server_close()
        result = subprocess.run(args, env=env, capture_output=True, text=True, timeout=14)
        check('unreachable authority fails with no proxy fallback', result.returncode != 0)
    finally:
        server.shutdown()
        server.server_close()

(ROOT / 'test-output/website-bootstrap-integration.json').write_text(json.dumps({
    'checks': checks, 'transport': 'loopback TLS fixture only', 'hostNetworkMutations': False,
    'rootWorkerExecuted': False, 'realPFEnforcementVerified': False}, indent=2) + '\n')
