import base64,json,tempfile,time,unittest,urllib.parse
from pathlib import Path
from unittest.mock import patch
import test_recovery as base
import payments,integration_config
from scripts import register_accounts
from cryptography.hazmat.primitives import hashes,serialization
from cryptography.hazmat.primitives.asymmetric import padding,rsa
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

class Integrations(base.Recovery):
    def test_26_registration_export_import_and_membership_gate(self):
        batch,rows=self.batch('register26');a=self.inventory_action(rows[0],'mailbox_ready',provider_reference='fake-mail')
        self.assertEqual(self.customer.call('/api/admin/registration/export',{'batch_id':batch})[0],403)
        code,jobs=self.admin.call('/api/admin/registration/export',{'batch_id':batch});self.assertEqual(code,200,jobs);self.assertEqual(len(jobs['jobs']),1)
        j=jobs['jobs'][0];j.update(outcome='registered',note='测试环境人工确认已注册，未充值会员');payload={'format':1,'results':[j]}
        self.assertEqual(self.admin.call('/api/admin/registration/import',payload)[1]['imported'],1)
        self.assertEqual(self.admin.call('/api/admin/registration/import',payload)[1]['imported'],0)
        a=next(r for r in self.admin.call('/api/admin/ops')[1]['accounts'] if r['id']==a['id'])
        self.assertEqual(a['status'],'registered_pending_subscription')
        self.assertEqual(self.admin.call('/api/admin/ops/account',{'id':a['id'],'version':a['version'],'action':'assign','order_id':'none','evidence':'未充值'})[0],409)
        a=self.inventory_action(a,'platform_ready',expires_on='2099-01-01');self.assertEqual(a['status'],'ready')
        j['note']='改写结果';self.assertEqual(self.admin.call('/api/admin/registration/import',payload)[0],409)
    def test_27_portable_registration_rejects_untrusted_url(self):
        with tempfile.TemporaryDirectory() as folder:
            file=Path(folder)/'jobs.json';job={'job_id':'RJ'+'a'*24,'email':'test@example.com','product_id':'gpt','start_url':'https://evil.example/'}
            file.write_text(json.dumps({'format':1,'jobs':[job]}))
            with self.assertRaises(ValueError):register_accounts.jobs_from(file)
            job['start_url']=register_accounts.START['gpt'];file.write_text(json.dumps({'format':1,'jobs':[job]}));self.assertEqual(len(register_accounts.jobs_from(file)),1)
    def test_28_online_payment_query_idempotency_and_ownership(self):
        class Fake:
            s={'mchid':'test-merchant'}
            def create(self,row):return 'weixin://wxpay/bizpayurl?test'
            def query(self,row):return {'id':row['id'],'reference':'TEST-ONLINE-28','amount_cents':row['amount_cents'],'paid':True}
        before=self.wallet_balance()
        with patch.object(payments,'provider',return_value=Fake()):
            body={'provider':'wechat','amount_cents':100,'request_key':'online28'}
            code,r=self.customer.call('/api/payments/create',body);self.assertEqual(code,200,r);ident=r['payment']['id'];self.assertEqual(r['payment']['status'],'pending')
            self.assertEqual(self.customer.call('/api/payments/create',body)[1]['payment']['id'],ident)
            body['amount_cents']=200;self.assertEqual(self.customer.call('/api/payments/create',body)[0],409)
            self.assertEqual(self.other.call('/api/payments/check',{'id':ident})[0],404)
            self.assertEqual(self.customer.call('/api/payments/check',{'id':ident})[1]['payment']['status'],'paid')
            self.assertEqual(self.customer.call('/api/payments/check',{'id':ident})[0],200)
            self.assertEqual(self.wallet_balance(),before+100)
            body['request_key']='online28duplicate';body['amount_cents']=100
            second=self.customer.call('/api/payments/create',body)[1]['payment']['id']
            self.assertEqual(self.customer.call('/api/payments/check',{'id':second})[0],409)
            self.assertEqual(self.wallet_balance(),before+100)
    def test_29_mismatched_amount_and_unknown_creation_do_not_credit(self):
        class Fake:
            s={'mchid':'test'}
            def create(self,row):raise TimeoutError()
            def query(self,row):return {'id':row['id'],'reference':'TEST-29','amount_cents':999,'paid':True}
        before=self.wallet_balance()
        with patch.object(payments,'provider',return_value=Fake()):
            code,r=self.customer.call('/api/payments/create',{'provider':'wechat','amount_cents':100,'request_key':'online29'})
            self.assertEqual(code,200,r);self.assertEqual(r['payment']['status'],'unknown')
            self.assertEqual(self.customer.call('/api/payments/check',{'id':r['payment']['id']})[0],409)
        self.assertEqual(self.wallet_balance(),before)
    def key_material(self,folder):
        key=rsa.generate_private_key(public_exponent=65537,key_size=2048)
        pub=Path(folder)/'public.pem';pub.write_bytes(key.public_key().public_bytes(serialization.Encoding.PEM,serialization.PublicFormat.SubjectPublicKeyInfo));pub.chmod(0o600)
        apiv3=Path(folder)/'api.txt';apiv3.write_text('a'*32);apiv3.chmod(0o600)
        return key,pub,apiv3
    def test_30_wechat_signed_encrypted_callback_and_replay(self):
        with tempfile.TemporaryDirectory() as folder:
            key,pub,apiv3=self.key_material(folder)
            p=payments.Wechat({'mchid':'mch-test','appid':'app-test','platform_public_key_id':'PUB_KEY_ID_TEST','platform_public_key_file':str(pub),'api_v3_key_file':str(apiv3)},'https://example.test')
            p.create=lambda row:'weixin://wxpay/bizpayurl?test'
            with patch.object(payments,'provider',return_value=p):
                code,r=self.customer.call('/api/payments/create',{'provider':'wechat','amount_cents':321,'request_key':'online30'});self.assertEqual(code,200,r);ident=r['payment']['id']
                body={'appid':'app-test','mchid':'mch-test','out_trade_no':ident,'transaction_id':'TEST-WECHAT-30','trade_state':'SUCCESS','amount':{'total':321,'currency':'CNY'}}
                nonce='123456789012';cipher=AESGCM(b'a'*32).encrypt(nonce.encode(),json.dumps(body).encode(),b'transaction')
                event={'event_type':'TRANSACTION.SUCCESS','resource':{'algorithm':'AEAD_AES_256_GCM','nonce':nonce,'associated_data':'transaction','ciphertext':base64.b64encode(cipher).decode()}}
                raw=json.dumps(event).encode();stamp=str(int(time.time()));signature=key.sign((stamp+'\nnonce\n').encode()+raw+b'\n',padding.PKCS1v15(),hashes.SHA256())
                headers={'Wechatpay-Serial':'PUB_KEY_ID_TEST','Wechatpay-Timestamp':stamp,'Wechatpay-Nonce':'nonce','Wechatpay-Signature':base64.b64encode(signature).decode()}
                before=self.wallet_balance()
                for i in range(2):self.assertEqual(self.other.call('/api/payments/notify/wechat',event,headers)[0],200)
                self.assertEqual(self.wallet_balance(),before+321)
                bad=dict(headers);bad['Wechatpay-Signature']=base64.b64encode(b'bad').decode()
                self.assertEqual(self.other.call('/api/payments/notify/wechat',event,bad)[0],400)
                bad=dict(headers);bad['Wechatpay-Timestamp']='1'
                with self.assertRaises(payments.PaymentError):p.notification(bad,raw)
    def test_31_alipay_notification_signature_and_identity(self):
        with tempfile.TemporaryDirectory() as folder:
            key,pub,_=self.key_material(folder);p=payments.Alipay({'app_id':'app','seller_id':'seller','public_key_file':str(pub)},'https://example.test')
            body={'app_id':'app','seller_id':'seller','out_trade_no':'Ptest','trade_no':'ALIPAY31','trade_status':'TRADE_SUCCESS','total_amount':'1.23','sign_type':'RSA2'}
            message='&'.join(k+'='+v for k,v in sorted(body.items()) if k!='sign_type')
            body['sign']=base64.b64encode(key.sign(message.encode(),padding.PKCS1v15(),hashes.SHA256())).decode()
            self.assertEqual(p.notification({},urllib.parse.urlencode(body).encode())['amount_cents'],123)
            body['total_amount']='100'
            with self.assertRaises(payments.PaymentError):p.notification({},urllib.parse.urlencode(body).encode())
    def test_32_configuration_secrets_not_returned_and_disabled_payment(self):
        self.assertEqual(self.customer.call('/api/admin/integrations')[0],403)
        with patch.object(integration_config,'load',return_value={}):
            code,options=self.customer.call('/api/payments');self.assertEqual(code,200,options);self.assertEqual(options['channels'],[])
            code,r=self.admin.call('/api/admin/integrations');self.assertEqual(code,200);self.assertFalse(r['integrations']['wechat']['configured'])
            self.assertEqual(self.customer.call('/api/payments/create',{'provider':'wechat','amount_cents':100,'request_key':'disabled32'})[0],409)

    def test_33_qr_image_ownership_and_manual_configuration(self):
        class Fake:
            s={'mchid':'test-qr'}
            def create(self,row):return 'weixin://wxpay/bizpayurl?test-not-real-money'
        with patch.object(payments,'provider',return_value=Fake()):
            r=self.customer.call('/api/payments/create',{'provider':'wechat','amount_cents':100,'request_key':'online33'})[1]
            ident=r['payment']['id'];url='/api/payments/'+ident+'/qr'
            with self.customer.opener.open(self.base+url) as response:
                image=response.read();self.assertEqual(response.headers['Content-Type'],'image/png');self.assertTrue(image.startswith(b'\x89PNG'))
            self.assertEqual(self.other.call(url)[0],404)
        with tempfile.TemporaryDirectory() as folder:
            file=Path(folder)/'manual.png';file.write_bytes(image)
            with patch.object(integration_config,'load',return_value={'manual_payment':{'wechat_qr_file':str(file),'payee_name':'测试收款方'}}):
                code,r=self.customer.call('/api/payments');self.assertEqual(code,200,r);self.assertEqual(r['manual_channels'],['wechat'])
                self.assertNotIn(str(file),json.dumps(r))
                with self.customer.opener.open(self.base+'/api/payments/manual/wechat') as response:self.assertEqual(response.read(),image)

if __name__=='__main__':unittest.main(verbosity=2)
