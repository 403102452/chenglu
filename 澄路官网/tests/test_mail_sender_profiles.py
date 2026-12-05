"""Synthetic mail only: authenticated rotating senders and localized Gmail folders."""
import imaplib,time,unittest
from unittest.mock import patch
import mailbox_codes as mail
import integration_config

PROFILE='anthropic-login-v1'
def message(sender='no-reply-Random_AB12@mail.anthropic.com',recipient='alice@example.test',code='123456',auth='dkim=pass header.i=@mail.anthropic.com;'):
    return ('Authentication-Results: mx.google.com; '+auth+'\r\nFrom: '+sender+'\r\nTo: '+recipient+'\r\nSubject: Verify email\r\n\r\nVerification code: '+code).encode()

class SenderProfiles(unittest.TestCase):
    def parse(self,raw,**kwargs):
        return mail.extract_code(raw,'alice@example.test',[],require_gmail_auth=True,sender_profile=PROFILE,**kwargs)
    def test_rotating_sender_requires_exact_authenticated_domain(self):
        for sender in ('no-reply@mail.anthropic.com','no-reply-NewSuffix_2@mail.anthropic.com'):
            self.assertEqual(self.parse(message(sender=sender)),'123456')
        for raw in (message(sender='no-reply-X@mail.anthropic.com.evil.test'),message(sender='support@mail.anthropic.com'),message(auth='dkim=fail header.i=@mail.anthropic.com;'),message(auth='dkim=pass header.i=@mail.anthropic.com.evil.test;'),message(recipient='bob@example.test'),message().replace(b'mx.google.com;',b'attacker.test;'),message().replace(b'Verification code:',b'Reset password verification code:')):
            with self.subTest(raw=raw):self.assertIsNone(self.parse(raw))
        self.assertIsNone(mail.extract_code(message(),'alice@example.test',[],sender_profile=PROFILE))
    def test_profile_is_explicit_and_product_bound(self):
        self.assertIsNone(mail.extract_code(message(),'alice@example.test',[],True))
        self.assertEqual(integration_config.sender_products({'sender_profiles':{'claude':PROFILE}}),['claude'])
        self.assertEqual(integration_config.sender_products({'sender_profiles':{'gpt':PROFILE}}),[])
        self.assertEqual(integration_config.sender_products({'sender_profiles':{'claude':'*'}}),[])
        with self.assertRaises(mail.MailboxError):mail.sender_options({'sender_profiles':{'muse':PROFILE}},'muse')
        with self.assertRaises(mail.MailboxError):mail.read_email('alice@example.test','FAKE',[],sender_profile=PROFILE)
    def test_gmail_lists_failure_keeps_inbox(self):
        class Fake:
            def list(self):raise imaplib.IMAP4.error('not available')
        self.assertEqual(mail.gmail_folders(Fake()),['INBOX'])
    def test_localized_spam_newest_valid_mail_and_freshness(self):
        now=int(time.time());calls=[];spam='"[Gmail]/&V4NXPpCuTvY-"';all_mail='"[Gmail]/&YkBnCZCuTvY-"'
        messages={'INBOX':[(now-30,message(code='111111'))],all_mail:[],spam:[(now-301,message(code='222222')),(now-10,message(code='333333')),(now-5,message(recipient='bob@example.test',code='444444')),(now-1,message(auth='dkim=fail header.i=@mail.anthropic.com;',code='555555'))]}
        class IMAP:
            def __init__(self,*args,**kwargs):assert kwargs['ssl_context'].check_hostname
            def login(self,*args):pass
            def list(self):return 'OK',[b'(\\HasNoChildren \\All) "/" '+all_mail.encode(),b'(\\HasNoChildren \\Junk) "/" '+spam.encode()]
            def select(self,folder,readonly):
                assert readonly;calls.append(('select',folder));self.folder=folder;return 'OK',[]
            def uid(self,command,*args):
                if command=='search':
                    assert '"alice@example.test"' in args
                    return 'OK',[' '.join(str(i) for i in range(len(messages[self.folder]))).encode()]
                assert command=='fetch' and 'BODY.PEEK[]' in args[1]
                received,raw=messages[self.folder][int(args[0])]
                stamp=time.strftime('%d-%b-%Y %H:%M:%S +0000',time.gmtime(received))
                return 'OK',[(f'1 (INTERNALDATE "{stamp}" RFC822.SIZE {len(raw)})'.encode(),raw)]
            def logout(self):calls.append(('logout',))
        with patch.object(mail.imaplib,'IMAP4_SSL',IMAP):
            args=dict(host='imap.gmail.com',at=now,sender_profile=PROFILE,login_address='owner@gmail.com')
            result=mail.read_email('alice@example.test','FAKE',[],since=now-15,**args)
            self.assertEqual(result['code'],'333333');self.assertEqual(result['received_at'],now-10)
            self.assertIsNone(mail.read_email('alice@example.test','FAKE',[],since=now-9,**args)['code'])
        self.assertIn(('select',spam),calls);self.assertEqual(calls[-1],('logout',))

if __name__=='__main__':unittest.main()
