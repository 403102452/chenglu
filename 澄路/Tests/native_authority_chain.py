"""Production Swift model/HTTP -> Node gateway -> Python device API -> mail parser.

All listeners use ephemeral loopback ports and the website owns a disposable DB.
Only the IMAP socket is replaced: sender/recipient/link parsing and consumption
transactions run unmodified. No real mail, keychain, browser or PF/DNS changes.
"""
import contextlib,hashlib,imaplib,json,os,selectors,socket,subprocess,sys,tempfile,threading,time,uuid
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[1]
SITE=ROOT.parent/'澄路官网'
sys.path[:0]=[str(SITE),str(SITE/'tests')]
from test_client_native_login import DeviceLogin,app,mail
import client_authority

PROBE=ROOT/'.build/native-authority-chain'
checks=[]
def check(name,passed):
    assert passed,name
    checks.append(name);print('PASS',name,flush=True)

original_connect=socket.socket.connect
def local_connect(sock,address):
    if isinstance(address,tuple):assert address[0] in ('127.0.0.1','::1'),'external socket forbidden'
    return original_connect(sock,address)

def native(origin,device,account,mode):
    payload=json.dumps({'origin':origin,'token':device['deviceToken'],'account':account,'mode':mode})
    run=subprocess.run([str(PROBE)],input=payload,text=True,capture_output=True,timeout=22)
    assert run.returncode==0,'native assertion failed for '+mode
    assert device['deviceToken'] not in run.stdout+run.stderr,'credential leaked to output'
    return json.loads(run.stdout)

class Redirect(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_GET(self):
        self.server.requests+=1
        if self.server.destination:
            self.send_response(302);self.send_header('Location',self.server.destination)
        else:self.send_response(200)
        self.send_header('Content-Length','0');self.end_headers()

def main():
    DeviceLogin.setUpClass();case=DeviceLogin();case.setUp();results=[]
    try:
        with tempfile.TemporaryDirectory(prefix='chenglu-native-chain-') as folder:
            authority=Path(folder)/'website-authority.json'
            authority.write_text(json.dumps({'origin':case.base,'publicKeyPEM':client_authority.public_key(app.DB.parent),'instanceId':'fixture-native-authority-chain','localTest':True}));authority.chmod(0o600)
            script='import {createWebsiteGateway} from '+json.dumps((ROOT/'Business/src/website-gateway.mjs').as_uri())+';const a=createWebsiteGateway({folder:'+json.dumps(folder)+'});a.server.listen(0,"127.0.0.1",()=>console.log(a.server.address().port));'
            with tempfile.TemporaryFile(mode='w+') as gateway_errors:
                process=subprocess.Popen([str(ROOT/'Resources/node'),'--input-type=module','-e',script],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=gateway_errors,text=True)
                try:
                    with selectors.DefaultSelector() as select:
                        select.register(process.stdout,selectors.EVENT_READ);assert select.select(10),'gateway start timeout'
                        origin='http://127.0.0.1:'+str(int(process.stdout.readline()))
                    for mode in ('login','invite','cancel','waiting-pause','ready-pause','ready-conflict','revoked','refund'):
                        device,account,license,order=case.seed()
                        address=account+'@example.test';secret='synthetic-imap-password-'+uuid.uuid4().hex
                        link='https://claude.ai/'+('join/team' if mode=='invite' else 'magic-link')+'#synthetic-'+uuid.uuid4().hex
                        if mode=='invite':
                            code,value=case.admin.call('/api/admin/accounts/credentials',{'id':account,'version':0,'pickup_url':'https://claude.ai/join/synthetic-team','confirmed':True,'password':'Test-admin-93751'})
                            assert code==200,'invite fixture credentials rejected'
                        mid='<'+uuid.uuid4().hex+'@example.test>';mail_calls=[]
                        raw=('From: no-reply@mail.anthropic.com\r\nTo: '+address+'\r\nMessage-ID: '+mid+'\r\nSubject: Sign in\r\n\r\nSign in: '+link).encode()
                        class FakeIMAP:
                            def __init__(self,host,port,**kw):
                                assert host=='imap.migadu.com' and port==993 and kw['ssl_context'].check_hostname
                                mail_calls.append('tls')
                            def login(self,email,password):assert email==address and password==secret
                            def select(self,folder,readonly):assert folder=='INBOX' and readonly;return 'OK',[]
                            def logout(self):mail_calls.append('logout')
                            def uid(self,command,*args):
                                if command=='search':
                                    assert args[-2:] == ('TO','"'+address+'"');return 'OK',[b'1']
                                assert command=='fetch' and args[1]=='(INTERNALDATE RFC822.SIZE BODY.PEEK[]<0.131073>)'
                                mail_calls.append('peek')
                                if mode in ('cancel','waiting-pause'):time.sleep(1.6)
                                if mode in ('revoked','refund'):
                                    with app.connect() as c:
                                        if mode=='revoked':c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(device['deviceId'],))
                                        else:c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(order,))
                                meta=('1 (RFC822.SIZE '+str(len(raw))+' INTERNALDATE '+imaplib.Time2Internaldate(time.time())+')').encode()
                                return 'OK',[(meta,raw)]
                        cfg={'pickup':{'accounts':{account:{'imap_password_file':'fixture','allowed_senders':['no-reply@mail.anthropic.com']}}}}
                        with patch.object(mail.config,'load',return_value=cfg),patch.object(mail.config,'secret',return_value=secret),patch.object(mail.imaplib,'IMAP4_SSL',FakeIMAP):
                            result=native(origin,device,account,mode)
                            # A cancelled network request may leave an already-running server
                            # mailbox read finishing independently; wait for this exact read.
                            deadline=time.monotonic()+3
                            while mail_calls.count('logout')<mail_calls.count('tls') and time.monotonic()<deadline:time.sleep(.025)
                        check(mode+': real native/gateway/authority/parser chain',mail_calls==['tls','peek','logout'])
                        with app.connect() as c:
                            waits=c.execute('SELECT * FROM client_login_waits WHERE device_id=?',(device['deviceId'],)).fetchall()
                            assert len(waits)==1
                            state=waits[0]['state']
                            digest=hashlib.sha256((address.lower()+'\n'+mid).encode()).hexdigest()
                            consumed=c.execute('SELECT COUNT(*) FROM client_login_consumed WHERE digest=?',(digest,)).fetchone()[0]
                            stored=' '.join(str(tuple(r)) for r in waits)
                        delivered=mode in ('login','invite','ready-pause','ready-conflict')
                        check(mode+': exact single-use delivery state',consumed==int(delivered) and state==('delivered' if delivered else 'cancelled' if mode in ('cancel','waiting-pause') else 'waiting'))
                        check(mode+': no mail secret or link retained in wait records',all(x not in stored for x in (link,secret,device['deviceToken'])))
                        if delivered:
                            code,again=case.poll(device,waits[0]['id'])
                            check(mode+': consumed session cannot deliver again',code==200 and again['data']['state']=='ended')
                        results.append(result)
                    check('gateway has no local entitlement or payment store',not (Path(folder)/'business.sqlite').exists() and not (Path(folder)/'secrets.json').exists())
                    gateway_errors.seek(0);check('gateway did not emit errors or credential output',not gateway_errors.read())
                finally:
                    process.terminate()
                    try:process.wait(timeout=5)
                    except subprocess.TimeoutExpired:process.kill();process.wait(timeout=5)
                    process.stdout.close()

            target=ThreadingHTTPServer(('127.0.0.1',0),Redirect);target.requests=0;target.destination=None
            redirect=ThreadingHTTPServer(('127.0.0.1',0),Redirect);redirect.requests=0;redirect.destination='http://127.0.0.1:'+str(target.server_port)+'/stolen'
            for server in (target,redirect):threading.Thread(target=server.serve_forever,daemon=True).start()
            try:
                result=native('http://127.0.0.1:'+str(redirect.server_port),device,account,'transport')
                check('native bearer transport refuses redirects before target receives a request',result['redirectRejected'] and redirect.requests==1 and target.requests==0)
                check('native bearer transport refuses non-canonical loopback origins',result['invalidOriginsRejected']==5)
            finally:
                for server in (target,redirect):server.shutdown();server.server_close()
        output={'checks':checks,'count':len(checks),'scenarios':results,'productionSwiftModelAndHTTP':True,'productionNodeGateway':True,'productionPythonDeviceAPIAndMailParser':True,'imapSocket':'synthetic only','realBrowserOpened':False,'realKeychainAccess':False,'hostNetworkModified':False,'realMacNetworkAcceptance':False}
        out=ROOT/'test-output/native-authority-chain-summary.json';out.write_text(json.dumps(output,ensure_ascii=False,indent=2)+'\n')
        print(str(len(checks))+' cross-project chain checks passed',flush=True)
    finally:case.tearDown();DeviceLogin.tearDownClass()

if __name__=='__main__':
    with patch.object(socket.socket,'connect',local_connect):main()
