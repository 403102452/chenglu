"""Server evidence persistence. All HTTP and supplier fixtures are isolated."""
import base64
import hashlib
import json
import time
import unittest
import uuid
from unittest.mock import patch

import client_reputation
import test_client_authority as authority
import test_workflow as base

app = base.app


def ipqs_raw():
    return {'success': True, 'fraud_score': 10, 'country_code': 'US',
            'request_id': 'private-supplier-reference', 'timezone': 'America/New_York',
            **{k: False for k in ('tor', 'active_tor', 'recent_abuse', 'bot_status', 'proxy', 'vpn')}}


class EvidenceNormalization(unittest.TestCase):
    def test_ipqs_metadata_is_bounded_and_has_no_raw_supplier_reference(self):
        with patch('client_reputation.time.time', return_value=1000):
            result = client_reputation.evaluate(ipqs_raw(), '1.1.1.1')
        self.assertEqual(result['provider'], 'ipqs')
        self.assertEqual(result['evidenceType'], 'commercial-ip-reputation')
        self.assertEqual(result['policyVersion'], 'ipqs-v1')
        self.assertEqual(result['checkedAt'], 1000000)
        self.assertEqual(result['validUntil'], 87400000)
        self.assertEqual(result['fraudScore'], 10)
        self.assertEqual(result['providerRequestDigest'], hashlib.sha256(ipqs_raw()['request_id'].encode()).hexdigest())
        self.assertNotIn(ipqs_raw()['request_id'], json.dumps(result))

    def test_bad_provider_types_are_unknown_not_exceptions_or_passes(self):
        for country in (None, [], {}, 3):
            self.assertEqual(client_reputation.evaluate(dict(ipqs_raw(), country_code=country), '1.1.1.1')['verdict'], 'unknown')
        for field, value in [('validUntil', None), ('validUntil', 'tomorrow'), ('validUntil', float('nan')), ('validUntil', 10**400),
                             ('checkedAt', True), ('fraudScore', 101), ('asn', 1.5), ('reason', {'secret': 'x'})]:
            with self.subTest(field=field, value=value):
                result = client_reputation.receipt_evidence({'verdict': 'passed', field: value})
                self.assertEqual(result['verdict'], 'unknown')

    def test_excluded_still_has_auditable_ipqs_evidence(self):
        result = client_reputation.evaluate(dict(ipqs_raw(), recent_abuse=True), '1.1.1.1')
        self.assertEqual(result['verdict'], 'excluded')
        self.assertEqual(result['provider'], 'ipqs')


class ReputationPersistence(unittest.TestCase):
    setUpClass = classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass = classmethod(base.Workflow.tearDownClass.__func__)
    setUp = authority.ClientAuthority.setUp
    tearDown = authority.ClientAuthority.tearDown
    paid = authority.ClientAuthority.paid
    activate = authority.ClientAuthority.activate
    call_device = authority.ClientAuthority.call_device

    def fixture(self):
        order, license = self.paid()
        _, device = self.activate(license)
        request = {'ip': '1.1.1.1', 'reportId': str(uuid.uuid4()), 'sourceDigest': 'a'*64}
        return order, license, device, request

    def issue(self, device, request, evidence):
        with patch('client_reputation.lookup', return_value=evidence):
            code, response = self.call_device(device, 'screening-reputation', request)
        self.assertEqual(code, 200, response)
        envelope = response['data']
        return envelope, json.loads(base64.b64decode(envelope['payload']))

    def rows(self, device):
        with app.connect() as c:
            return c.execute('SELECT * FROM client_reputation_receipts WHERE device_id=? ORDER BY issued_at',
                             (device['deviceId'],)).fetchall()

    def test_exact_signed_receipt_is_encrypted_and_scoped(self):
        order, license, device, request = self.fixture()
        evidence = client_reputation.evaluate(ipqs_raw(), request['ip'])
        envelope, payload = self.issue(device, request, evidence)
        rows = self.rows(device)
        self.assertEqual(len(rows), 1)
        row = rows[0]
        for column, value in [('id', payload['id']), ('order_id', order), ('license_id', license['id']),
                              ('report_id', request['reportId']), ('source_digest', request['sourceDigest']),
                              ('revision', 1), ('route', 'screening-reputation')]:
            self.assertEqual(row[column], value)
        self.assertEqual(row['envelope_digest'], hashlib.sha256(json.dumps(envelope, sort_keys=True, separators=(',', ':')).encode()).hexdigest())
        self.assertEqual(app.client_authority._open(app.DATA, row['id'], row['sealed_envelope']), envelope)
        self.assertNotIn(request['ip'], row['sealed_envelope'])
        self.assertNotIn(envelope['payload'], row['sealed_envelope'])
        self.assertNotIn(device['deviceToken'], json.dumps(dict(row)))
        from cryptography.hazmat.primitives.serialization import load_pem_public_key
        load_pem_public_key(app.client_authority.public_key(app.DATA).encode()).verify(
            base64.b64decode(envelope['signature']), base64.b64decode(envelope['payload']))

    def test_provider_fields_cannot_override_signed_identity_or_leak_raw_data(self):
        _, _, device, request = self.fixture()
        fake = {'verdict': 'passed', 'reason': 'fixture', 'deviceId': 'other', 'ip': '8.8.8.8',
                'id': 'forged', 'expiresAt': 10**15, 'evidenceMode': 'test', 'topic': 'forged',
                'raw': {'password': 'not-for-receipt'}, 'sessionKey': 'not-for-receipt'}
        _, payload = self.issue(device, request, fake)
        self.assertEqual(payload['deviceId'], device['deviceId'])
        self.assertEqual(payload['ip'], request['ip'])
        self.assertEqual(payload['evidenceMode'], 'live')
        self.assertEqual(payload['topic'], 'claude-screening')
        self.assertLessEqual(payload['expiresAt'] - payload['issuedAt'], 86400000)
        self.assertNotIn('not-for-receipt', json.dumps(payload))
        self.assertNotEqual(payload['id'], 'forged')

    def test_cached_check_keeps_original_supplier_expiry_and_history(self):
        _, _, device, request = self.fixture()
        with patch('client_reputation.time.time', return_value=time.time()-300):
            evidence = client_reputation.evaluate(ipqs_raw(), request['ip'])
        first, a = self.issue(device, request, evidence)
        second, b = self.issue(device, request, evidence)
        self.assertNotEqual(a['id'], b['id'])
        self.assertEqual(a['checkedAt'], b['checkedAt'])
        self.assertEqual(a['expiresAt'], evidence['validUntil'])
        self.assertEqual(b['expiresAt'], evidence['validUntil'])
        self.assertEqual(len(self.rows(device)), 2)

    def test_stale_evidence_is_recorded_as_unknown(self):
        _, _, device, request = self.fixture()
        _, value = self.issue(device, request, {'verdict': 'passed', 'validUntil': 1})
        self.assertEqual(value['verdict'], 'unknown')
        self.assertEqual(value['expiresAt']-value['issuedAt'], 30000)
        self.assertEqual(self.rows(device)[0]['verdict'], 'unknown')

    def test_revoke_during_lookup_leaves_no_receipt(self):
        _, _, device, request = self.fixture()
        def lookup(ip):
            with app.connect() as c:
                c.execute('UPDATE client_devices SET revoked=1 WHERE id=?', (device['deviceId'],))
            return client_reputation.evaluate(ipqs_raw(), ip)
        with patch('client_reputation.lookup', side_effect=lookup):
            self.assertEqual(self.call_device(device, 'screening-reputation', request)[0], 403)
        self.assertEqual(self.rows(device), [])

    def test_encryption_failure_cannot_return_or_store_a_success_receipt(self):
        _, _, device, request = self.fixture()
        with patch('client_reputation.lookup', return_value={'verdict': 'passed'}), \
             patch.object(app.client_authority, '_seal', side_effect=app.operations.OpsError('fixture storage unavailable', 503)):
            code, response = self.call_device(device, 'screening-reputation', request)
        self.assertEqual(code, 503)
        self.assertNotIn('data', response)
        self.assertEqual(self.rows(device), [])

    def test_free_evidence_remains_distinct_and_does_not_grant_coverage(self):
        import free_ip_screening
        from test_free_ip_screening import fixture
        _, _, device, request = self.fixture()
        path = app.DATA/'ledger-free-fixture.json'
        free_ip_screening.save(fixture(), path)
        _, value = self.issue(device, request, free_ip_screening.lookup(request['ip'], path=path))
        self.assertEqual(value['verdict'], 'passed')
        self.assertEqual(value['evidenceType'], 'public-feed-screening')
        self.assertNotIn('fraudScore', value)
        self.assertNotIn('coverage', value)
        row = self.rows(device)[0]
        stored = app.client_authority._open(app.DATA, row['id'], row['sealed_envelope'])
        self.assertEqual(json.loads(base64.b64decode(stored['payload'])), value)


if __name__ == '__main__':
    unittest.main()
