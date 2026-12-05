"""Pinned mTLS control transport. Never follows redirects or falls back to IPC.
TLS key material is loaded from private open descriptors, not mutable filenames.
"""
import contextlib,hashlib,http.client,ipaddress,json,os,re,socket,ssl,stat,threading
from pathlib import Path

@contextlib.contextmanager
def private_open(path,limit=65536):
    if not isinstance(path,str) or not Path(path).is_absolute():raise ValueError('private file required')
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW)
    try:
        st=os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid!=os.geteuid() or st.st_mode&0o077 or st.st_nlink!=1 or st.st_size>limit:raise ValueError('unsafe private file')
        with os.fdopen(fd,'rb',closefd=False) as stream:yield stream
    finally:os.close(fd)

def validate(value):
    fields={'transport','host','port','serverName','caFile','certFile','keyFile','serverCertificateSHA256'}
    if not isinstance(value,dict) or set(value)!=fields or value['transport']!='mtls':raise ValueError('invalid control transport')
    ip=ipaddress.IPv4Address(value['host'])
    if ip.is_unspecified or ip.is_multicast or str(ip)!=value['host']:raise ValueError('invalid control address')
    if type(value['port']) is not int or not 1<=value['port']<=65535:raise ValueError('invalid port')
    if not isinstance(value['serverName'],str) or not re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?',value['serverName']):raise ValueError('invalid TLS identity')
    if not isinstance(value['serverCertificateSHA256'],str) or not re.fullmatch('[a-f0-9]{64}',value['serverCertificateSHA256']):raise ValueError('server pin required')
    for k in ('caFile','certFile','keyFile'):
        with private_open(value[k]):pass
    return dict(value)

class PinnedHTTPS(http.client.HTTPConnection):
    def __init__(self,config):
        self.config=validate(config)
        super().__init__(config['host'],config['port'],timeout=5)
        # Do not use create_default_context: SSLKEYLOGFILE must not enable logs.
        self.context=ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        self.context.minimum_version=ssl.TLSVersion.TLSv1_2
        self.context.set_ciphers('ECDHE+AESGCM')
        with private_open(config['caFile']) as f:self.context.load_verify_locations(cadata=f.read(65537).decode('ascii'))
        with private_open(config['certFile']) as cert,private_open(config['keyFile']) as key:
            # Explicit empty password prevents OpenSSL prompting on stdin for an
            # unsupported encrypted key in this unattended worker.
            self.context.load_cert_chain('/dev/fd/'+str(cert.fileno()),'/dev/fd/'+str(key.fileno()),password='')
    def connect(self):
        self.sock=socket.create_connection((self.host,self.port),self.timeout)
        try:
            self.sock=self.context.wrap_socket(self.sock,server_hostname=self.config['serverName'])
            fingerprint=hashlib.sha256(self.sock.getpeercert(binary_form=True)).hexdigest()
            if fingerprint!=self.config['serverCertificateSHA256']:raise ssl.SSLError('server identity rejected')
        except Exception:
            self.close();raise

def call(config,body):
    data=json.dumps(body,separators=(',',':')).encode()
    if len(data)>8192:raise ValueError('request too large')
    conn=PinnedHTTPS(config)
    held=[None];response=None
    def expire():
        sock=conn.sock or held[0]
        if sock:
            try:sock.shutdown(socket.SHUT_RDWR)
            except OSError:pass
            conn.close()
    timer=threading.Timer(5,expire);timer.daemon=True;timer.start()
    try:
        conn.request('POST','/control',data,{'Host':config['serverName']+':'+str(config['port']),'Content-Type':'application/json','Connection':'close'})
        held[0]=conn.sock
        response=conn.getresponse();raw=response.read(65537)
        if len(raw)>65536:raise ValueError('response too large')
        if response.status!=200:
            error=RuntimeError('control rejected');error.status=response.status;raise error
        value=json.loads(raw)
        if not isinstance(value,dict) or set(value)!={'data'} or not isinstance(value['data'],dict):raise ValueError('invalid response')
        return value['data']
    finally:
        timer.cancel()
        if response:response.close()
        conn.close()
