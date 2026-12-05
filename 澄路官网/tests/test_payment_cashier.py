"""Alipay cashier tests use temporary storage, generated keys and no external payments."""
import base64,json,tempfile,time,unittest,urllib.request,urllib.parse,urllib.error
from pathlib import Path
from unittest.mock import patch
from cryptography.hazmat.primitives import hashes,serialization
from cryptography.hazmat.primitives.asymmetric import padding,rsa
import test_workflow as base
import payments

class PaymentCashier(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)

    def setUp(self):
        self.tempkeys=tempfile.TemporaryDirectory();self.addCleanup(self.tempkeys.cleanup)
        self.key=rsa.generate_private_key(public_exponent=65537,key_size=2048)
        folder=Path(self.tempkeys.name)
        private=folder/'private.pem';public=folder/'public.pem'
        private.write_bytes(self.key.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()))
        public.write_bytes(self.key.public_key().public_bytes(serialization.Encoding.PEM,serialization.PublicFormat.SubjectPublicKeyInfo))
        private.chmod(0o600);public.chmod(0o600)
        self.p=payments.Alipay({'app_id':'test-app','seller_id':'test-seller','private_key_file':str(private),'public_key_file':str(public)},'https://example.test')

    def balance(self):return self.customer.call('/api/ops/wallet')[1]['balance_cents']

    def create(self,key):
        with patch.object(self.p,'create',return_value='https://qr.alipay.com/TEST-NOT-A-PAYMENT'):
            code,r=self.customer.call('/api/payments/create',{'provider':'alipay','amount_cents':123,'request_key':key})
        self.assertEqual(code,200,r);return r['payment']

    def notification(self,row,**overrides):
        body={'app_id':'test-app','seller_id':'test-seller','out_trade_no':row['id'],'trade_no':'TEST-'+row['id'],'trade_status':'TRADE_SUCCESS','total_amount':'1.23','sign_type':'RSA2',**overrides}
        message='&'.join(k+'='+v for k,v in sorted(body.items()) if k!='sign_type')
        body['sign']=base64.b64encode(self.key.sign(message.encode(),padding.PKCS1v15(),hashes.SHA256())).decode()
        req=urllib.request.Request(self.base+'/api/payments/notify/alipay',data=urllib.parse.urlencode(body).encode(),headers={'Content-Type':'application/x-www-form-urlencoded'})
        try:
            with urllib.request.urlopen(req) as r:return r.status,r.read()
        except urllib.error.HTTPError as r:return r.code,r.read()

    def test_precreate_sdk_fields_and_identity(self):
        path='alipay.aop.api.DefaultAlipayClient.DefaultAlipayClient.execute'
        with patch(path,return_value=json.dumps({'code':'10000','out_trade_no':'Ptest','qr_code':'https://qr.alipay.com/TEST'})) as execute:
            self.assertEqual(self.p.create({'id':'Ptest','amount_cents':123}),'https://qr.alipay.com/TEST')
            params=execute.call_args.args[0].get_params();body=json.loads(params['biz_content'])
            self.assertEqual(params['method'],'alipay.trade.precreate')
            self.assertEqual(params['notify_url'],'https://example.test/api/payments/notify/alipay')
            self.assertEqual(body['total_amount'],'1.23');self.assertEqual(body['seller_id'],'test-seller')
            self.assertEqual(body['qr_code_timeout_express'],'15m')
        for response in ({'out_trade_no':'wrong','qr_code':'https://qr.alipay.com/TEST'}, {'out_trade_no':'Ptest','qr_code':'https://evil.example/TEST'}):
            with patch.object(self.p,'request',return_value=response),self.assertRaises(payments.PaymentError):self.p.create({'id':'Ptest','amount_cents':123})

    def test_unscanned_order_not_found_is_not_failure_or_credit(self):
        with patch.object(payments,'provider',return_value=self.p):
            row=self.create('cashier-unscanned');before=self.balance()
            with patch('alipay.aop.api.DefaultAlipayClient.DefaultAlipayClient.execute',return_value=json.dumps({'code':'40004','sub_code':'ACQ.TRADE_NOT_EXIST'})):
                code,r=self.customer.call('/api/payments/check',{'id':row['id']})
            self.assertEqual(code,200,r);self.assertEqual(r['payment']['status'],'pending');self.assertEqual(self.balance(),before)

    def test_signed_callback_late_payment_and_replay(self):
        with patch.object(payments,'provider',return_value=self.p):
            row=self.create('cashier-late');before=self.balance()
            with base.app.connect() as c:c.execute('UPDATE payment_intents SET created_at=? WHERE id=?',(int(time.time())-901,row['id']))
            self.assertEqual(self.customer.call('/api/payments/'+row['id']+'/qr')[0],409)
            for _ in range(2):self.assertEqual(self.notification(row),(200,b'success'))
            self.assertEqual(self.balance(),before+123)
            self.assertEqual(self.customer.call('/api/payments/check',{'id':row['id']})[1]['payment']['status'],'paid')
            # A delayed closed notification must not overwrite paid.
            self.assertEqual(self.notification(row,trade_status='TRADE_CLOSED'),(200,b'success'))
            self.assertEqual(self.customer.call('/api/payments/check',{'id':row['id']})[1]['payment']['status'],'paid')

    def test_wrong_amount_identity_and_tampering_never_credit(self):
        with patch.object(payments,'provider',return_value=self.p):
            row=self.create('cashier-reject');before=self.balance()
            for fields in ({'total_amount':'9.99'},{'seller_id':'wrong'},{'app_id':'wrong'}):
                self.assertGreaterEqual(self.notification(row,**fields)[0],400)
            self.assertEqual(self.balance(),before)
            self.assertEqual(self.other.call('/api/payments/'+row['id']+'/qr')[0],404)
            self.assertEqual(self.other.call('/api/payments/check',{'id':row['id']})[0],404)

    def test_query_checks_seller_and_closed_state(self):
        with patch.object(payments,'provider',return_value=self.p):
            row=self.create('cashier-closed');before=self.balance()
            result={'out_trade_no':row['id'],'seller_id':'wrong','total_amount':'1.23','trade_status':'TRADE_SUCCESS','trade_no':'TEST-QUERY'}
            with patch.object(self.p,'request',return_value=result):self.assertEqual(self.customer.call('/api/payments/check',{'id':row['id']})[0],400)
            result.pop('seller_id');result.update(trade_status='TRADE_CLOSED')
            with patch.object(self.p,'request',return_value=result):
                code,r=self.customer.call('/api/payments/check',{'id':row['id']})
            self.assertEqual(code,200,r);self.assertEqual(r['payment']['status'],'closed')
            self.assertEqual(self.balance(),before)
            self.assertEqual(self.customer.call('/api/payments/'+row['id']+'/qr')[0],409)

    def test_expiry_metadata_does_not_leak_payment_link(self):
        with patch.object(payments,'provider',return_value=self.p):
            row=self.create('cashier-expiry')
            self.assertEqual(row['expires_at']-row['created_at'],900)
            self.assertFalse(row['qr_expired']);self.assertNotIn('code_url',row)
            with patch.object(payments.time,'time',return_value=row['expires_at']):
                expired=self.customer.call('/api/payments')[1]['payments']
            self.assertTrue(next(p for p in expired if p['id']==row['id'])['qr_expired'])

if __name__=='__main__':unittest.main(verbosity=2)
