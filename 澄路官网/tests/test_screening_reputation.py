"""HTTP acceptance of owned-subscription screening; no supplier calls or real data."""
import base64
import json
import os
import unittest
import uuid
from unittest.mock import patch

import test_workflow as base
import test_client_authority as authority

app = base.app


class ScreeningReputation(unittest.TestCase):
    setUpClass = classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass = classmethod(base.Workflow.tearDownClass.__func__)
    setUp = authority.ClientAuthority.setUp
    tearDown = authority.ClientAuthority.tearDown
    paid = authority.ClientAuthority.paid
    activate = authority.ClientAuthority.activate
    call_device = authority.ClientAuthority.call_device

    def fixture(self):
        _, license = self.paid()
        _, device = self.activate(license)
        request = {'ip': '1.1.1.1', 'reportId': str(uuid.uuid4()), 'sourceDigest': 'a' * 64}
        return license, device, request

    def test_unconfigured_receipt_is_unknown_signed_and_bound_to_device_report(self):
        _, device, request = self.fixture()
        with patch.dict(os.environ, {'CHENGLU_IP_PROVIDER':'free','CHENGLU_FREE_IP_DATA':str(app.DATA/'missing-free-data.json'), 'CHENGLU_IPQS_KEY_FILE': ''}):
            code, response = self.call_device(device, 'screening-reputation', request)
        self.assertEqual(code, 200, response)
        envelope = response['data']
        payload = base64.b64decode(envelope['payload'])
        from cryptography.hazmat.primitives.serialization import load_pem_public_key
        load_pem_public_key(app.client_authority.public_key(app.DATA).encode()).verify(
            base64.b64decode(envelope['signature']), payload)
        value = json.loads(payload)
        self.assertEqual(value['verdict'], 'unknown')
        for name in ('ip', 'reportId', 'sourceDigest'):
            self.assertEqual(value[name], request[name])
        self.assertEqual(value['deviceId'], device['deviceId'])
        self.assertLessEqual(value['expiresAt'] - value['issuedAt'], 30000)
        # The original managed-exit API must still reject unassigned addresses.
        self.assertEqual(self.call_device(device, 'reputation', request)[0], 403)

    def test_free_dataset_reaches_signed_device_api_and_admin_status(self):
        import free_ip_screening as free
        from test_free_ip_screening import fixture
        import time
        _, device, request = self.fixture()
        snapshot=app.DATA/'free-ip-test.json';data=fixture();free.save(data,snapshot)
        with patch.dict(os.environ,{'CHENGLU_IP_PROVIDER':'free','CHENGLU_FREE_IP_DATA':str(snapshot),'CHENGLU_IPQS_KEY_FILE':''}):
            code,response=self.call_device(device,'screening-reputation',request)
            self.assertEqual(code,200,response)
            value=json.loads(base64.b64decode(response['data']['payload']))
            self.assertEqual(value['verdict'],'passed');self.assertEqual(value['policyVersion'],'public-feeds-v1');self.assertEqual(value['listHits'],0)
            self.assertLessEqual(value['expiresAt'],data['expiresAt']*1000)
            self.assertNotIn('country',value);self.assertNotIn('timezone',value)
            status,admin=self.admin.call('/api/admin/integrations')
            self.assertEqual(status,200);self.assertTrue(admin['free_ip_screening']['configured'])
            self.assertEqual(self.customer.call('/api/admin/integrations')[0],403)
            data['blocklist'][request['ip']]=4;free.save(data,snapshot)
            code,response=self.call_device(device,'screening-reputation',request)
            self.assertEqual(json.loads(base64.b64decode(response['data']['payload']))['verdict'],'excluded')
            with patch('free_ip_screening.time.time',return_value=time.time()+1000):
                code,response=self.call_device(device,'screening-reputation',request)
            self.assertEqual(json.loads(base64.b64decode(response['data']['payload']))['verdict'],'unknown')

    def test_rejected_requests_never_consume_external_lookup(self):
        license, device, request = self.fixture()
        with patch.object(app.client_reputation, 'lookup') as lookup:
            self.assertEqual(self.call_device({'deviceToken': 'invalid'}, 'screening-reputation', request)[0], 401)
            for ip in ('127.0.0.1', '10.0.0.1', '::1', 'not-an-ip'):
                self.assertEqual(self.call_device(device, 'screening-reputation', dict(request, ip=ip))[0], 400)
            response = base.Client(self.base).call('/api/client/device/screening-reputation', request,
                {'Authorization': 'Bearer ' + device['deviceToken'], 'Origin': self.base})
            self.assertEqual(response[0], 403)
            with app.connect() as c:
                c.execute('INSERT OR REPLACE INTO client_customer_status(user_id,banned) SELECT user_id,1 FROM client_licenses WHERE id=?', (license['id'],))
            try:
                self.assertEqual(self.call_device(device, 'screening-reputation', request)[0], 403)
            finally:
                with app.connect() as c:
                    c.execute('DELETE FROM client_customer_status WHERE user_id=(SELECT user_id FROM client_licenses WHERE id=?)', (license['id'],))
            lookup.assert_not_called()

    def test_revocation_during_lookup_does_not_issue_a_passing_receipt(self):
        _, device, request = self.fixture()
        def revoke(ip):
            with app.connect() as c:
                c.execute('UPDATE client_devices SET revoked=1 WHERE id=?', (device['deviceId'],))
            return {'verdict': 'passed', 'reason': 'isolated fixture'}
        with patch.object(app.client_reputation, 'lookup', side_effect=revoke):
            code, response = self.call_device(device, 'screening-reputation', request)
        self.assertEqual(code, 403, response)
        self.assertNotIn('data', response)

    def test_device_lookup_rate_limit_prevents_extra_supplier_queries(self):
        _, device, request = self.fixture()
        with patch.object(app.client_reputation, 'lookup', return_value={'verdict': 'unknown', 'reason': 'isolated fixture'}) as lookup:
            for _ in range(12):
                self.assertEqual(self.call_device(device, 'screening-reputation', request)[0], 200)
            self.assertEqual(self.call_device(device, 'screening-reputation', request)[0], 429)
            self.assertEqual(lookup.call_count, 12)


if __name__ == '__main__':
    unittest.main()
