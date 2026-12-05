"""Synthetic forwarded mail through the real parser and device HTTP route."""
import copy,hashlib,imaplib,time,unittest
from unittest.mock import patch
import client_login_mail as adapter
import mailbox_codes
from operations import OpsError
from test_client_native_login import DeviceLogin,app

CFG={'mail':{'provider':'cloudflare','domain':'example.test','forward_to':'owner@gmail.com'},
     'pickup':{'customer_login_enabled':True,'imap_host':'imap.gmail.com','forwarded':{
         'domain':'example.test','login_address':'owner@gmail.com','password_file':'synthetic',
         'sender_profiles':{'claude':'anthropic-login-v1'}}}}

def message(address,auth='pass',url='https://claude.ai/magic-link#synthetic',mid='<synthetic@example.test>'):
    return (f'From: no-reply-unique@mail.anthropic.com\r\nTo: {address}\r\n'
            f'Delivered-To: owner@gmail.com\r\nMessage-ID: {mid}\r\n'
            f'Authentication-Results: mx.google.com; dkim={auth} header.i=@mail.anthropic.com;\r\n'
            'Subject: Sign in to Claude\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n'
            f'Sign in: {url}\r\n').encode()

class Gmail:
    def __init__(self,rows,address):
        self.rows=rows;self.address=address;self.closed=False;self.folder=None
        self.metadata_reads=0;self.body_reads=0
    def list(self):return 'OK',[b'(\\All) "/" "[Gmail]/All Mail"',b'(\\Junk) "/" "[Gmail]/Spam"']
    def select(self,folder,readonly):
        assert readonly;self.folder=folder;return 'OK',[]
    def selected(self):
        if isinstance(self.rows,dict):return self.rows.get(self.folder,[])
        return [(index+100,stamp,raw) for index,(stamp,raw) in enumerate(self.rows)]
    def uid(self,command,*args):
        rows=self.selected()
        if command=='search':
            assert '"'+self.address+'"' in args
            return 'OK',[' '.join(map(str,range(1,len(rows)+1))).encode()]
        assert command=='fetch'
        ident,received,raw=rows[int(args[0])-1]
        meta=f'1 (RFC822.SIZE {len(raw)} X-GM-MSGID {ident} INTERNALDATE {imaplib.Time2Internaldate(received)})'.encode()
        if 'BODY.PEEK' in args[1]:
            # Shared with the legacy OTP tests, whose reader remains capped at
            # 64 KiB. The new device link reader requests Gmail metadata + 128 KiB.
            limit=131073 if 'X-GM-MSGID' in args[1] else 65537
            assert f'BODY.PEEK[]<0.{limit}>' in args[1];self.body_reads+=1
            return 'OK',[(meta,raw)]
        assert args[1]=='(INTERNALDATE RFC822.SIZE X-GM-MSGID)';self.metadata_reads+=1
        return 'OK',[meta]
    def logout(self):self.closed=True

class ForwardedMail(unittest.TestCase):
    def setUp(self):
        self.cfg=copy.deepcopy(CFG);self.now=int(time.time())
        self.account={'id':'a','email':'owned@example.test','product_id':'claude'}
        self.p=patch.object(adapter.config,'load',return_value=self.cfg);self.p.start();self.addCleanup(self.p.stop)
        self.s=patch.object(adapter.config,'secret',return_value='SYNTHETIC');self.s.start();self.addCleanup(self.s.stop)
    def read(self,rows,consumed=(),kind='login'):
        fake=Gmail(rows,self.account['email']);self.last_mail=fake
        with patch.object(mailbox_codes,'verified_imap',return_value=fake) as connect:
            result=adapter.read_login_mail(self.account,self.now,kind,consumed,at=self.now)
        connect.assert_called_once_with('imap.gmail.com','owner@gmail.com','SYNTHETIC',timeout=4)
        self.assertTrue(fake.closed);return result
    def test_shared_inbox_authenticated_dynamic_sender_and_replay(self):
        row=(self.now,message(self.account['email']))
        result=self.read([row]);self.assertEqual(set(result),{'url','messageDigest','replayDigests'})
        self.assertEqual(result['url'],'https://claude.ai/magic-link#synthetic')
        self.assertIsNone(self.read([row],{result['messageDigest']}))
    def test_reject_foreign_forged_stale_reset_and_non_magic_mail(self):
        cases=[(self.now,message('other@example.test')),
               (self.now,message(self.account['email'],auth='fail')),
               (self.now-6,message(self.account['email'])),
               (self.now,message(self.account['email']).replace(b'Sign in:',b'Reset password:'))]
        for row in cases:
            with self.subTest(row=cases.index(row)):self.assertIsNone(self.read([row]))
        self.assertIsNone(self.read([(self.now,message(self.account['email'],url='https://claude.ai/login#not-magic'))]))
    def test_config_disabled_domain_mismatch_and_invalid_kind(self):
        self.assertIsNone(self.read([],kind='invite'))
        with self.assertRaises(mailbox_codes.MailboxError):self.read([],kind='unknown')
        self.cfg['pickup']['customer_login_enabled']=False
        with self.assertRaises(OpsError):self.read([])
        self.cfg['pickup']['customer_login_enabled']=True
        self.cfg['mail']['domain']='another.test'
        with self.assertRaises(OpsError):self.read([])
    def test_config_rotated_during_read_discards_result(self):
        def changed(*args,**kwargs):
            self.cfg['pickup']['forwarded']['password_file']='changed'
            return {'login_url':'https://claude.ai/magic-link#discard'}
        with patch('client_forwarded_mail.read_links',side_effect=changed),self.assertRaises(mailbox_codes.MailboxError):
            adapter.read_login_mail(self.account,self.now,'login',at=self.now)

    def test_invite_plain_and_html_require_correct_kind_and_official_path(self):
        url='https://claude.ai/join/team#invite-fixture'
        raw=message(self.account['email'],url=url).replace(b'Sign in',b'Accept team invitation')
        self.assertEqual(self.read([(self.now,raw)],kind='invite')['url'],url)
        html=raw.replace(b'text/plain',b'text/html').replace(('Accept team invitation: '+url).encode(),('<a href="'+url+'">Join team</a>').encode())
        self.assertEqual(self.read([(self.now,html)],kind='invite')['url'],url)
        self.assertIsNone(self.read([(self.now,raw)],kind='login'))
        self.assertIsNone(self.read([(self.now,message(self.account['email']))],kind='invite'))
        for invalid in ('http://claude.ai/join/team','https://claude.ai:443/join/team','https://u@claude.ai/join/team','https://claude.ai.evil/join/team','https://claude.ai/join/../login','https://claude.ai/join/team%0a','https://claude.ai/joined','https://claude.ai/join#'+'x'*4096):
            self.assertIsNone(self.read([(self.now,message(self.account['email'],url=invalid))],kind='invite'))

    def test_forwarding_does_not_weaken_recipient_or_sender_binding(self):
        raw=message(self.account['email'])
        cases=[raw.replace(b'To: owned@example.test',b'To: owned@example.test, foreign@example.test'),
               raw.replace(b'To: owned@example.test',b'To: foreign@example.test\r\nX-Original-To: owned@example.test'),
               raw.replace(b'Delivered-To: owner@gmail.com',b'Cc: foreign@example.test\r\nDelivered-To: owner@gmail.com'),
               raw.replace(b'Delivered-To: owner@gmail.com',b'Delivered-To: foreign@gmail.com'),
               raw.replace(b'To: owned@example.test\r\n',b''),
               raw.replace(b'Message-ID: <synthetic@example.test>\r\n',b''),
               raw.replace(b'Message-ID: <synthetic@example.test>',b'Message-ID: <synthetic@example.test>\r\nMessage-ID: <second@example.test>'),
               raw.replace(b'Authentication-Results: mx.google.com;',b'Authentication-Results: forged.example;'),
               raw.replace(b'header.i=@mail.anthropic.com;',b'header.i=@mail.anthropic.com.evil;'),
               raw.replace(b'From: no-reply-unique@mail.anthropic.com',b'From: support@evil.example')]
        for i,value in enumerate(cases):
            with self.subTest(case=i):self.assertIsNone(self.read([(self.now,value)]))
        self.cfg['pickup']['forwarded']['allowed_senders']={'claude':['attacker@example.test']}
        with self.assertRaises(mailbox_codes.MailboxError):self.read([])

    def test_exact_configured_official_sender_can_deliver_invite(self):
        forwarded=self.cfg['pickup']['forwarded'];forwarded['sender_profiles']={}
        forwarded['allowed_senders']={'claude':['invites@anthropic.com']}
        raw=message(self.account['email'],url='https://claude.ai/join/team#fixture')
        raw=raw.replace(b'no-reply-unique@mail.anthropic.com',b'invites@anthropic.com').replace(b'header.i=@mail.anthropic.com;',b'header.i=@anthropic.com;')
        self.assertIsNotNone(self.read([(self.now,raw)],kind='invite'))
        self.assertIsNone(self.read([(self.now,raw.replace(b'From: invites@anthropic.com',b'From: different@anthropic.com'))],kind='invite'))

    def test_message_id_and_link_both_prevent_replay_including_legacy_rows(self):
        first=message(self.account['email']);r=self.read([(self.now,first)])
        changed_url=message(self.account['email'],url='https://claude.ai/magic-link#changed')
        self.assertIsNone(self.read([(self.now,changed_url)],{r['messageDigest']}))
        changed_id=message(self.account['email'],mid='<forwarded-again@example.test>')
        self.assertIsNone(self.read([(self.now,changed_id)],set(r['replayDigests'])))
        legacy=hashlib.sha256((self.account['email']+'\n'+r['url']).encode()).hexdigest()
        self.assertIsNone(self.read([(self.now,first)],{legacy}))

    def test_clock_tolerance_size_and_ambiguous_mail(self):
        raw=message(self.account['email'])
        self.assertIsNotNone(self.read([(self.now-5,raw)]))
        for row in ((self.now-6,raw),(self.now+6,raw),(self.now,b'x'*131073)):
            self.assertIsNone(self.read([row]))
        two=raw+b'\r\nhttps://claude.ai/magic-link#second'
        self.assertIsNone(self.read([(self.now,two)]))

    def test_newest_across_folders_deduplication_and_total_body_budget(self):
        raw=message(self.account['email'])
        rows={'INBOX':[(100,self.now-4,raw)],'"[Gmail]/All Mail"':[(100,self.now-4,raw)],
              '"[Gmail]/Spam"':[(200,self.now,message(self.account['email'],url='https://claude.ai/join/team#latest'))]}
        self.assertEqual(self.read(rows,kind='invite')['url'],'https://claude.ai/join/team#latest')
        self.assertEqual(self.last_mail.body_reads,2)
        many={folder:[(base+i,self.now,message(self.account['email'],mid=f'<{base+i}@example.test>')) for i in range(30)]
              for folder,base in [('INBOX',100),('"[Gmail]/All Mail"',200),('"[Gmail]/Spam"',300)]}
        self.assertIsNotNone(self.read(many))
        self.assertEqual(self.last_mail.metadata_reads,45);self.assertEqual(self.last_mail.body_reads,15)

    def test_changed_metadata_cannot_deliver_and_imap_errors_close(self):
        fake=Gmail([(self.now,message(self.account['email']))],self.account['email']);original=fake.uid
        def changed(command,*args):
            status,records=original(command,*args)
            if command=='fetch' and 'BODY.PEEK' in args[1]:records=[(records[0][0].replace(b'X-GM-MSGID 100',b'X-GM-MSGID 999'),records[0][1])]
            return status,records
        fake.uid=changed
        with patch.object(mailbox_codes,'verified_imap',return_value=fake):
            self.assertIsNone(adapter.read_login_mail(self.account,self.now,'login',at=self.now))
        self.assertTrue(fake.closed)
        fake=Gmail([],self.account['email']);fake.uid=lambda *args:(_ for _ in ()).throw(imaplib.IMAP4.error('synthetic'))
        with patch.object(mailbox_codes,'verified_imap',return_value=fake),self.assertRaises(mailbox_codes.MailboxError):
            adapter.read_login_mail(self.account,self.now,'invite',at=self.now)
        self.assertTrue(fake.closed)

class DeviceGmailHTTP(unittest.TestCase):
    setUpClass=classmethod(DeviceLogin.setUpClass.__func__)
    tearDownClass=classmethod(DeviceLogin.tearDownClass.__func__)
    setUp=DeviceLogin.setUp
    tearDown=DeviceLogin.tearDown
    paid=DeviceLogin.paid
    activate=DeviceLogin.activate
    call_device=DeviceLogin.call_device
    seed=DeviceLogin.seed
    start=DeviceLogin.start
    poll=DeviceLogin.poll
    def test_device_http_delivers_real_parser_result_once_without_secret_storage(self):
        device,account,_,_=self.seed();started=self.start(device,account)
        address=account+'@example.test';fake=Gmail([(int(time.time()),message(address))],address)
        with patch.object(adapter.config,'load',return_value=copy.deepcopy(CFG)),patch.object(adapter.config,'secret',return_value='SYNTHETIC-GMAIL-SECRET'),patch.object(mailbox_codes,'verified_imap',return_value=fake):
            status,result=self.poll(device,started['requestId'])
            self.assertEqual(status,200,result)
            self.assertEqual(result['data'],{'state':'ready','url':'https://claude.ai/magic-link#synthetic'})
            self.assertEqual(self.poll(device,started['requestId'])[1]['data']['state'],'ended')
        with app.connect() as c:
            persisted=str([tuple(r) for r in c.execute('SELECT * FROM client_login_consumed')])
            persisted+=str([tuple(r) for r in c.execute('SELECT * FROM client_login_waits')])
            self.assertNotIn('magic-link',persisted);self.assertNotIn('SYNTHETIC-GMAIL-SECRET',persisted)

    def test_invite_http_consumes_message_and_link_and_rejects_replay(self):
        device,account,_,_=self.seed();started=self.start(device,account,kind='invite')
        address=account+'@example.test';url='https://claude.ai/join/team#single-use-fixture'
        rows=[(int(time.time()),message(address,url=url))]
        with patch.object(adapter.config,'load',return_value=copy.deepcopy(CFG)),patch.object(adapter.config,'secret',return_value='SYNTHETIC-GMAIL-SECRET'),patch.object(mailbox_codes,'verified_imap',side_effect=lambda *args,**kwargs:Gmail(rows,address)):
            code,value=self.poll(device,started['requestId']);self.assertEqual(code,200,value)
            self.assertEqual(value['data'],{'state':'ready','url':url})
            self.assertEqual(self.poll(device,started['requestId'])[1]['data']['state'],'ended')
            second=self.start(device,account,kind='invite')
            self.assertEqual(self.poll(device,second['requestId'])[1]['data']['state'],'waiting')
            rows[0]=(int(time.time()),message(address,url=url,mid='<forwarded-again@example.test>'))
            with app.connect() as c:c.execute('UPDATE client_login_waits SET next_poll=0 WHERE id=?',(second['requestId'],))
            self.assertEqual(self.poll(device,second['requestId'])[1]['data']['state'],'waiting')
        with app.connect() as c:
            hashes=[x[0] for x in c.execute('SELECT digest FROM client_login_consumed')]
            self.assertIn(hashlib.sha256((address.lower()+'\n<synthetic@example.test>').encode()).hexdigest(),hashes)
            self.assertIn(hashlib.sha256((address.lower()+'\n'+url).encode()).hexdigest(),hashes)
            serialized=str([tuple(x) for x in c.execute('SELECT * FROM client_login_waits')])
            self.assertNotIn('single-use-fixture',serialized);self.assertNotIn('SYNTHETIC-GMAIL-SECRET',serialized)

if __name__=='__main__':unittest.main()
