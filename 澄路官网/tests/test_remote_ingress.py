"""Website orders through actual pinned mTLS into a disposable ingress process."""
import copy,json,os,select,subprocess,time,unittest,uuid
from pathlib import Path
from unittest.mock import patch
import test_ingress_authority as local
import test_workflow as base
import ingress_authority as ingress
import ingress_transport
app=base.app

class RemoteIngress(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        base.Workflow.setUpClass.__func__(cls)
        cls.folder=app.DATA/'remote-ingress';cls.folder.mkdir(mode=0o700)
        cls.err=(app.DATA/'remote-stderr.txt').open('wb');node=Path(__file__).resolve().parents[2]/'澄路/Resources/node'
        cls.proc=subprocess.Popen([str(node),str(Path(__file__).with_name('remote_ingress_fixture.mjs')),str(cls.folder)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=cls.err)
        if not select.select([cls.proc.stdout],[],[],15)[0]:raise RuntimeError('mTLS fixture startup timeout')
        cls.ports=json.loads(cls.proc.stdout.readline());cls.cfg={'control':cls.ports['control'],'server':'127.0.0.1','port':cls.ports['port'],'tls':False,'expectedIPv4':'8.8.4.4'}
        cls.cfgpath=app.DATA/'ingress-config.json';cls.cfgpath.write_text(json.dumps(cls.cfg));cls.cfgpath.chmod(0o600)
    tearDownClass=classmethod(local.WebsiteIngress.tearDownClass.__func__)
    setUp=local.WebsiteIngress.setUp
    order=local.WebsiteIngress.order
    action=local.WebsiteIngress.action
    new=local.WebsiteIngress.new
    pay=local.WebsiteIngress.pay
    license=local.WebsiteIngress.license
    device=local.WebsiteIngress.device
    config=local.WebsiteIngress.config
    update=local.WebsiteIngress.update
    prepare=local.WebsiteIngress.prepare
    request=local.WebsiteIngress.request
    provision=local.WebsiteIngress.provision
    job=local.WebsiteIngress.job
    row=local.WebsiteIngress.row
    tunnel=local.WebsiteIngress.tunnel
    echo=local.WebsiteIngress.echo
    settled=local.WebsiteIngress.settled
    def test_paid_assignment_metering_and_single_user_revocation_over_mtls(self):
        _,_,d,a,p=self.provision();_,_,other,b,q=self.provision()
        first,status=self.tunnel(p);self.assertIn(b'200',status);second,status=self.tunnel(q);self.assertIn(b'200',status)
        self.echo(first,b'private-fixture-content');self.echo(second,b'independent-user');self.worker.sync(a['id'])
        v=self.job(a);self.assertEqual(v['authority'],'pinned-mutual-tls');self.assertGreater(v['usage']['uploadBytes'],0)
        self.assertNotIn(p['password'],json.dumps(v));self.assertNotIn('private-fixture-content',json.dumps(v))
        self.assertEqual(self.admin.call('/api/admin/network/ingress/cancel',{'id':a['id'],'confirmed':True})[0],200);self.settled(a)
        self.assertEqual(self.config(d)['exits'],[]);self.assertTrue(self.config(other)['exits']);self.echo(second,b'still-available')
        self.assertIn(b'407',self.tunnel(p)[1]);self.assertEqual(self.job(a)['connections'],0)
        with app.connect() as c:
            receipt=c.execute("SELECT receipt FROM upstream_tasks WHERE license_id=? AND state='completed'",(self.row(a)['license_id'],)).fetchone()[0]
            self.assertIn('pinned-mutual-tls',receipt)
    def test_unknown_client_pin_and_wrong_server_identity_never_create_user(self):
        body={'action':'put-user','user':{'username':'forbidden_fixture','password':'synthetic-forbidden-credential-123456','expectedRevision':0,'policy':{}}}
        for change in [{'serverName':'wrong.test'},{'serverCertificateSHA256':'0'*64},{'certFile':str(self.folder/'keys/other.pem'),'keyFile':str(self.folder/'keys/other.key')}]:
            cfg=copy.deepcopy(self.cfg);cfg['control'].update(change)
            with self.assertRaises(ingress.ControlError):ingress.control(cfg,body)
        with self.assertRaises(ingress.ControlError) as caught:ingress.control(self.cfg,{'action':'status','username':'forbidden_fixture'})
        self.assertEqual(caught.exception.status,404)
    def test_remote_config_change_stops_job_without_moving_credentials(self):
        _,_,d,j,_=self.provision();cfg=copy.deepcopy(self.cfg);cfg['control']['serverCertificateSHA256']='0'*64
        calls=[];worker=ingress.Worker(app.connect,app.DATA,cfg,rpc=lambda c,b:calls.append(b));worker.sync(j['id'])
        self.assertEqual(calls,[]);self.assertEqual(self.job(j)['state'],'review-required');self.assertEqual(self.config(d)['exits'],[])
    def test_invalid_private_files_and_transport_cannot_enable_plaintext_fallback(self):
        for change in [{'transport':'http'},{'serverCertificateSHA256':''},{'host':'::1'},{'serverName':'user@host'}]:
            with self.assertRaises(ValueError):ingress_transport.validate(dict(self.cfg['control'],**change))
        key=Path(self.cfg['control']['keyFile']);key.chmod(0o644)
        try:
            with self.assertRaises(ValueError):ingress_transport.validate(self.cfg['control'])
        finally:key.chmod(0o600)
        link=self.folder/'key-link';link.symlink_to(key)
        with self.assertRaises(OSError):ingress_transport.validate(dict(self.cfg['control'],keyFile=str(link)))
        cfg=copy.deepcopy(self.cfg);cfg['directory']=str(self.folder);self.cfgpath.write_text(json.dumps(cfg))
        try:
            with self.assertRaises(Exception):ingress.configuration()
        finally:self.cfgpath.write_text(json.dumps(self.cfg))
    def test_display_feed_identifies_remote_receipt_and_no_secrets(self):
        _,_,d,j,p=self.provision();nonce=str(uuid.uuid4())
        code,r=base.Client(self.base).call('/api/client/device/network-status',{'nonce':nonce},headers={'Authorization':'Bearer '+d['deviceToken']});self.assertEqual(code,200,r)
        import base64
        payload=json.loads(base64.b64decode(r['data']['payload']));self.assertEqual(payload['items'][0]['authority'],'pinned-mutual-tls');self.assertNotIn(p['password'],json.dumps(payload));self.assertNotIn('keyFile',json.dumps(payload))
    def test_tls_context_never_enables_environment_keylogging(self):
        target=self.folder/'not-created.keylog'
        with patch.dict(os.environ,{'SSLKEYLOGFILE':str(target)}):
            conn=ingress_transport.PinnedHTTPS(self.cfg['control']);self.assertIsNone(getattr(conn.context,'keylog_filename',None));conn.close()
        self.assertFalse(target.exists())

    def test_redirect_and_slow_drip_responses_have_no_fallback_and_bounded_deadline(self):
        import http.server,ssl,threading
        mode=['redirect'];seen=[]
        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self,*args):pass
            def do_POST(self):
                seen.append(self.path);self.rfile.read(int(self.headers.get('Content-Length','0')))
                if mode[0]=='redirect':
                    self.send_response(302);self.send_header('Location','https://elsewhere.invalid/');self.end_headers();self.wfile.write(b'{}');return
                self.send_response(200);self.send_header('Connection','close');self.end_headers()
                try:
                    for _ in range(80):self.wfile.write(b' ');self.wfile.flush();time.sleep(.1)
                except (OSError,ValueError):pass
        server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler);server.daemon_threads=True
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);context.minimum_version=ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(str(self.folder/'keys/server.pem'),str(self.folder/'keys/server.key'));context.load_verify_locations(str(self.folder/'keys/ca.pem'));context.verify_mode=ssl.CERT_REQUIRED
        server.socket=context.wrap_socket(server.socket,server_side=True);thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        cfg=copy.deepcopy(self.cfg);cfg['control']['port']=server.server_port
        try:
            with self.assertRaises(ingress.ControlError) as result:ingress.control(cfg,{'action':'status','username':'fixture'})
            self.assertEqual(result.exception.status,302);self.assertEqual(seen,['/control'])
            mode[0]='slow';started=time.monotonic()
            with self.assertRaises(ingress.ControlError):ingress.control(cfg,{'action':'status','username':'fixture'})
            self.assertLess(time.monotonic()-started,6.5);self.assertEqual(len(seen),2)
        finally:server.shutdown();server.server_close();thread.join(timeout=2)
