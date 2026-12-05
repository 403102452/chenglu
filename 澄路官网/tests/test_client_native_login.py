"""Disposable database, HTTP and synthetic TLS-IMAP only; no external services."""
import hashlib,time,unittest,uuid,imaplib,threading
from unittest.mock import patch
import test_workflow as base
import test_client_authority as authority_tests
import client_login,client_login_mail as mail
app=base.app

class DeviceLogin(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    setUp=authority_tests.ClientAuthority.setUp
    tearDown=authority_tests.ClientAuthority.tearDown
    paid=authority_tests.ClientAuthority.paid
    activate=authority_tests.ClientAuthority.activate
    call_device=authority_tests.ClientAuthority.call_device
    def seed(self):
        order,l=self.paid();_,d=self.activate(l);a='A'+uuid.uuid4().hex;batch='B'+uuid.uuid4().hex;stamp=int(time.time())
        with app.connect() as c:
            c.execute('INSERT INTO mailbox_batches VALUES(?,?,?,?)',(batch,'example.test','claude',stamp))
            c.execute("INSERT INTO account_inventory(id,batch_id,email,product_id,status,expires_at,order_id,created_at) VALUES(?,?,?,'claude','assigned',?,?,?)",(a,batch,a+'@example.test',stamp+3600,order,stamp))
        return d,a,l,order
    def start(self,d,a,kind='login'):
        code,r=self.call_device(d,'ai-accounts/login/start',{'accountId':a,'kind':kind});self.assertEqual(code,200,r);return r['data']
    def poll(self,d,ident):return self.call_device(d,'ai-accounts/login/poll',{'requestId':ident})
    def test_safe_listing_gray_and_cross_authority(self):
        d,a,l,order=self.seed();other,b,_,_=self.seed()
        code,r=self.call_device(d,'ai-accounts');self.assertEqual(code,200,r)
        row=r['data']['accounts'][0];self.assertEqual(set(row),{'id','label','email','tier','state','expiresAt','hasInvite','loginMode'})
        self.assertEqual(row['id'],a);self.assertEqual(row['loginMode'],'magic_link')
        self.assertEqual(self.call_device(other,'ai-accounts/login/start',{'accountId':a,'kind':'login'})[0],403)
        with app.connect() as c:c.execute('UPDATE account_inventory SET expires_at=? WHERE id=?',(int(time.time())-10,a))
        self.assertEqual(self.call_device(d,'ai-accounts')[1]['data']['accounts'][0]['state'],'expired')
        self.assertEqual(self.call_device(d,'ai-accounts/login/start',{'accountId':a,'kind':'login'})[0],403)
    def test_revoke_ban_refund_and_license_expiry(self):
        for change in ('device','ban','refund','license','account'):
            d,a,l,order=self.seed();started=self.start(d,a)
            with app.connect() as c:
                if change=='device':c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(d['deviceId'],))
                if change=='ban':c.execute('INSERT OR REPLACE INTO client_customer_status VALUES(?,1)',(l.get('user_id') or c.execute('SELECT user_id FROM orders WHERE id=?',(order,)).fetchone()[0],))
                if change=='refund':c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(order,))
                if change=='license':c.execute('UPDATE client_licenses SET expires=? WHERE id=?',(int(time.time())-1,l['id']))
                if change=='account':c.execute("UPDATE account_inventory SET status='revoked' WHERE id=?",(a,))
            self.assertEqual(self.poll(d,started['requestId'])[0],403,change)
            with app.connect() as c:c.execute('DELETE FROM client_customer_status')
    def test_wait_throttle_deliver_once_replay_and_foreign_poll(self):
        d,a,_,_=self.seed();other,b,_,_=self.seed();r=self.start(d,a);calls=[]
        def empty(*args):calls.append(1);return None
        with patch.object(client_login,'read_login_mail',side_effect=empty):
            self.assertEqual(self.poll(d,r['requestId'])[1]['data']['state'],'waiting');self.poll(d,r['requestId']);self.assertEqual(len(calls),1)
        self.assertEqual(self.poll(other,r['requestId'])[0],403)
        result={'url':'https://claude.ai/magic-link#fixture','messageDigest':hashlib.sha256(uuid.uuid4().bytes).hexdigest()}
        with app.connect() as c:c.execute('UPDATE client_login_waits SET next_poll=0 WHERE id=?',(r['requestId'],))
        with patch.object(client_login,'read_login_mail',return_value=result):
            ready=self.poll(d,r['requestId']);self.assertEqual(ready[1]['data'],dict(state='ready',url=result['url']))
            self.assertEqual(self.poll(d,r['requestId'])[1]['data']['state'],'ended')
            nxt=self.start(d,a);self.assertEqual(self.poll(d,nxt['requestId'])[1]['data']['state'],'waiting')
        with app.connect() as c:
            serialized=' '.join(str(tuple(x)) for x in c.execute('SELECT * FROM client_login_waits'))
            self.assertNotIn('fixture',serialized)
    def test_cancel_or_refund_during_imap_never_delivers(self):
        for mode in ('cancel','refund'):
            d,a,_,order=self.seed();r=self.start(d,a)
            def read(*args):
                with app.connect() as c:
                    c.execute('BEGIN IMMEDIATE')
                    if mode=='cancel':client_login.cancel(c,d['deviceToken'],{'requestId':r['requestId']})
                    else:c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(order,))
                return {'url':'https://claude.ai/magic-link#discard','messageDigest':'a'*64}
            with patch.object(client_login,'read_login_mail',side_effect=read):
                code,value=self.poll(d,r['requestId']);self.assertEqual(code,200 if mode=='cancel' else 403);self.assertNotIn('url',value.get('data',{}))
    def test_parallel_poll_uses_one_mail_read_and_one_delivery(self):
        d,a,_,_=self.seed();r=self.start(d,a);entered=threading.Event();release=threading.Event();results=[];calls=[]
        def reader(*args):
            calls.append(1);entered.set();self.assertTrue(release.wait(3))
            return {'url':'https://claude.ai/magic-link#parallel-fixture','messageDigest':hashlib.sha256(uuid.uuid4().bytes).hexdigest()}
        with patch.object(client_login,'read_login_mail',side_effect=reader):
            thread=threading.Thread(target=lambda:results.append(self.poll(d,r['requestId'])));thread.start()
            try:
                self.assertTrue(entered.wait(3));second=self.poll(d,r['requestId']);self.assertEqual(second[1]['data']['state'],'waiting')
            finally:release.set();thread.join(5)
        self.assertFalse(thread.is_alive());self.assertEqual(len(calls),1);self.assertEqual(results[0][1]['data']['state'],'ready')
        self.assertEqual(self.poll(d,r['requestId'])[1]['data']['state'],'ended')

    def test_replay_digest_validation_and_atomic_alias_consumption(self):
        for extra in ('not-a-list',['a'*64]*3,['not-hex'],[False]):
            d,a,_,_=self.seed();r=self.start(d,a)
            result={'url':'https://claude.ai/magic-link#fixture','messageDigest':hashlib.sha256(uuid.uuid4().bytes).hexdigest(),'replayDigests':extra}
            with patch.object(client_login,'read_login_mail',return_value=result):self.assertEqual(self.poll(d,r['requestId'])[0],503)
            with app.connect() as c:self.assertIsNone(c.execute('SELECT 1 FROM client_login_consumed WHERE digest=?',(result['messageDigest'],)).fetchone())
        d,a,_,_=self.seed();r=self.start(d,a);primary=hashlib.sha256(uuid.uuid4().bytes).hexdigest();alias=hashlib.sha256(uuid.uuid4().bytes).hexdigest()
        with app.connect() as c:c.execute('INSERT INTO client_login_consumed VALUES(?,?)',(alias,int(time.time())))
        with patch.object(client_login,'read_login_mail',return_value={'url':'https://claude.ai/magic-link#fixture','messageDigest':primary,'replayDigests':[alias]}):
            self.assertEqual(self.poll(d,r['requestId'])[1]['data']['state'],'waiting')
        with app.connect() as c:self.assertIsNone(c.execute('SELECT 1 FROM client_login_consumed WHERE digest=?',(primary,)).fetchone())

    def test_web_ticket_expiry_and_rebinding(self):
        for mode in ('expiry','rebind'):
            d,a,l,_=self.seed();_,other_license=self.paid()
            token=self.call_device(d,'web-login',{'target':'renew'})[1]['data']['url'].split('#ticket=')[1]
            with app.connect() as c:
                if mode=='expiry':c.execute('UPDATE client_web_tickets SET expires=? WHERE digest=?',(int(time.time())-1,hashlib.sha256(token.encode()).hexdigest()))
                else:c.execute('UPDATE client_devices SET license_id=? WHERE id=?',(other_license['id'],d['deviceId']))
            self.assertEqual(base.Client(self.base).call('/api/client/web-login/consume',{'ticket':token})[0],403)

    def test_limit_single_wait_and_expiry(self):
        d,a,_,_=self.seed();first=self.start(d,a);second=self.start(d,a)
        self.assertEqual(self.poll(d,first['requestId'])[1]['data']['state'],'ended')
        with app.connect() as c:c.execute('UPDATE client_login_waits SET expires=? WHERE id=?',(int(time.time())-1,second['requestId']))
        self.assertEqual(self.poll(d,second['requestId'])[1]['data']['state'],'ended')
        for _ in range(8):self.start(d,a)
        self.assertEqual(self.call_device(d,'ai-accounts/login/start',{'accountId':a,'kind':'login'})[0],429)
    def test_real_node_gateway_to_python_device_routes(self):
        import json,subprocess,tempfile,selectors
        from pathlib import Path
        import client_authority
        d,a,_,_=self.seed();client_root=Path(__file__).resolve().parents[2]/'澄路'
        with tempfile.TemporaryDirectory(prefix='chenglu-native-gateway-') as folder:
            authority=Path(folder)/'website-authority.json'
            authority.write_text(json.dumps({'origin':self.base,'publicKeyPEM':client_authority.public_key(app.DB.parent),'instanceId':'fixture-python-native-login','localTest':True}));authority.chmod(0o600)
            script="import {createWebsiteGateway} from "+json.dumps((client_root/'Business/src/website-gateway.mjs').as_uri())+";const app=createWebsiteGateway({folder:"+json.dumps(folder)+"});app.server.listen(0,'127.0.0.1',()=>console.log(app.server.address().port));"
            process=subprocess.Popen([str(client_root/'Resources/node'),'--input-type=module','-e',script],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
            try:
                with selectors.DefaultSelector() as selector:
                    selector.register(process.stdout,selectors.EVENT_READ);self.assertTrue(selector.select(10),'gateway startup timeout')
                    port=int(process.stdout.readline())
                gateway=base.Client('http://127.0.0.1:'+str(port));headers={'Authorization':'Bearer '+d['deviceToken']}
                code,result=gateway.call('/api/device/ai-accounts',headers=headers);self.assertEqual(code,200,result);self.assertEqual(result['data']['accounts'][0]['id'],a)
                code,r=gateway.call('/api/device/ai-accounts/login/start',{'accountId':a,'kind':'login'},headers);self.assertEqual(code,200,r);ident=r['data']['requestId']
                evidence={'url':'https://claude.ai/magic-link#cross-process-fixture','messageDigest':hashlib.sha256(uuid.uuid4().bytes).hexdigest()}
                with patch.object(client_login,'read_login_mail',return_value=evidence):
                    code,ready=gateway.call('/api/device/ai-accounts/login/poll',{'requestId':ident},headers);self.assertEqual(code,200,ready);self.assertEqual(ready['data'],dict(state='ready',url=evidence['url']))
                self.assertEqual(gateway.call('/api/device/ai-accounts/login/poll',{'requestId':ident},headers)[1]['data']['state'],'ended')
                self.assertEqual(gateway.call('/api/device/ai-accounts/login/cancel',{'requestId':ident},headers)[0],200)
                code,ticket=gateway.call('/api/device/web-login',{'target':'orders'},headers);self.assertEqual(code,200,ticket);self.assertTrue(ticket['data']['url'].startswith(self.base+'/client-login.html#ticket='))
            finally:
                process.terminate();process.wait(timeout=5);process.stdout.close()

    def test_web_ticket_single_use_allowlist_and_revalidation(self):
        d,a,_,_=self.seed()
        self.assertEqual(self.call_device(d,'web-login',{'target':'https://evil.test'})[0],400)
        code,r=self.call_device(d,'web-login',{'target':'tickets'});self.assertEqual(code,200,r)
        url=r['data']['url'];self.assertIn('/client-login.html#ticket=',url);token=url.split('#ticket=')[1]
        fresh=base.Client(self.base);code,r=fresh.call('/api/client/web-login/consume',{'ticket':token});self.assertEqual(code,200,r);self.assertEqual(r['data']['target'],'/account.html?view=tickets');self.assertEqual(fresh.call('/api/me')[1]['user']['role'],'customer')
        self.assertEqual(fresh.call('/api/client/web-login/consume',{'ticket':token})[0],403)
        token=self.call_device(d,'web-login',{'target':'orders'})[1]['data']['url'].split('#ticket=')[1]
        with app.connect() as c:c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(d['deviceId'],))
        self.assertEqual(fresh.call('/api/client/web-login/consume',{'ticket':token})[0],403)

class ReadOnlyMail(unittest.TestCase):
    def raw(self,recipient='owned@example.test',sender='no-reply@mail.anthropic.com',link='https://claude.ai/magic-link#one',mid='<one@example.test>'):
        return ('From: '+sender+'\r\nTo: '+recipient+'\r\nMessage-ID: '+mid+'\r\nSubject: Sign in\r\n\r\nSign in: '+link).encode()
    def test_strict_links_sender_recipient_and_content(self):
        senders=['no-reply@mail.anthropic.com'];parse=lambda raw:mail.extract(raw,'owned@example.test',senders,'login')
        self.assertIsNotNone(parse(self.raw()))
        for raw in [self.raw(recipient='other@example.test'),self.raw(sender='no-reply@mail.anthropic.com.evil'),self.raw(mid=''),self.raw(recipient='owned@example.test,other@example.test'),self.raw().replace(b'Sign in:',b'Reset password:'),b'x'*131073]:self.assertIsNone(parse(raw))
        for value in ['http://claude.ai/magic-link','https://claude.ai:443/magic-link','https://user@claude.ai/magic-link','https://claude.ai/magic-link-evil','https://claude.ai/login','https://claude.ai/join/../login','https://claude.ai/magic-link%0a','https://claude.ai.evil/magic-link','https://claude.ai/magic-link#'+('x'*4096)]:self.assertFalse(mail.allows_link(value),value[:70])
        self.assertTrue(mail.allows_link('https://claude.ai/join/team#token','invite'));self.assertFalse(mail.allows_link('https://claude.ai/join/team','login'))
    def test_tls_peek_max15_freshness_size_replay(self):
        stamp=int(time.time());seen=[];raw=self.raw();digest=mail.extract(raw,'owned@example.test',['no-reply@mail.anthropic.com'],'login')['messageDigest']
        class Fake:
            def __init__(self,host,port,**kw):self.outer=None;assert host=='imap.migadu.com' and port==993 and kw['ssl_context'].check_hostname
            def login(self,address,password):assert address=='owned@example.test'
            def select(self,folder,readonly):assert readonly;return 'OK',[]
            def logout(self):seen.append('logout')
            def uid(self,command,*args):
                if command=='search':return 'OK',[b' '.join(str(i).encode() for i in range(25))]
                seen.append(args[1]);assert 'BODY.PEEK' in args[1] and '131073' in args[1]
                meta=('1 (RFC822.SIZE '+str(len(raw))+' INTERNALDATE '+imaplib.Time2Internaldate(stamp)+')').encode()
                return 'OK',[(meta,raw)]
        cfg={'pickup':{'accounts':{'a':{'imap_password_file':'fixture','allowed_senders':['no-reply@mail.anthropic.com']}}}}
        with patch.object(mail.config,'load',return_value=cfg),patch.object(mail.config,'secret',return_value='synthetic'),patch.object(mail.imaplib,'IMAP4_SSL',Fake):
            result=mail.read_login_mail({'id':'a','email':'owned@example.test'},stamp,'login',at=stamp);self.assertEqual(result['messageDigest'],digest);self.assertEqual(len(seen),16)
            self.assertIsNone(mail.read_login_mail({'id':'a','email':'owned@example.test'},stamp,'login',{digest},at=stamp))
            self.assertIsNone(mail.read_login_mail({'id':'a','email':'owned@example.test'},stamp+6,'login',at=stamp+6))

if __name__=='__main__':unittest.main()
