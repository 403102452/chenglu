import copy
import gzip
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch
from email.utils import formatdate
import free_ip_screening as f
import client_reputation


def fixture(stamp=None):
    stamp = stamp or time.time()
    return {'schema':1,'policyVersion':f.POLICY,'generatedAt':stamp-10,'expiresAt':stamp+600,
            'sources':[{'url':url,'publishedAt':stamp-20,'sha256':str(i)*64} for i,url in enumerate((f.ASN_URL,f.FEED_URL),1)],
            'ranges':[[16843008,16843263,13335,'AU','CLOUDFLARE'],[134744064,134744319,15169,'US','GOOGLE']],
            'blocklist':{'8.8.8.9':3,'8.8.8.10':2}}


class FreeScreening(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.path=Path(self.temp.name)/'snapshot.json';self.now=time.time();self.data=fixture(self.now);f.save(self.data,self.path)
    def tearDown(self):self.temp.cleanup()
    def lookup(self,ip='8.8.8.8',**kwargs):return f.lookup(ip,path=self.path,now=kwargs.get('now',self.now))
    def test_clear_hit_uncertain_and_unknown_network(self):
        r=self.lookup();self.assertEqual(r['verdict'],'passed');self.assertEqual(r['asn'],15169);self.assertEqual(r['asnCountry'],'US');self.assertNotIn('country',r);self.assertNotIn('timezone',r);self.assertNotIn('score',r)
        self.assertEqual(r['policyVersion'],'public-feeds-v1');self.assertLessEqual(r['validUntil'],self.data['expiresAt']*1000)
        self.assertEqual(self.lookup('8.8.8.9')['verdict'],'excluded');self.assertEqual(self.lookup('8.8.8.10')['verdict'],'unknown');self.assertEqual(self.lookup('9.9.9.9')['verdict'],'unknown')
    def test_invalid_and_non_public_ip(self):
        for ip in ('127.0.0.1','10.1.2.3','203.0.113.1','::1','garbage'):
            with self.assertRaises(ValueError):self.lookup(ip)
    def test_stale_future_missing_corrupt_never_pass(self):
        self.assertEqual(self.lookup(now=self.now+601)['verdict'],'unknown');self.assertEqual(self.lookup(now=self.now-60)['verdict'],'unknown')
        self.path.unlink();self.assertEqual(self.lookup()['verdict'],'unknown')
        self.path.write_text('{');self.assertEqual(self.lookup()['verdict'],'unknown')
        f.save(self.data,self.path);env=json.loads(self.path.read_text());env['payload']=env['payload'].replace('GOOGLE','WRONG');self.path.write_text(json.dumps(env));self.assertEqual(self.lookup()['verdict'],'unknown')
    def test_invalid_ranges_sources_and_empty_feeds_rejected(self):
        changes=[{'ranges':[]},{'blocklist':{}},{'ranges':[[1,3,10,'US','x'],[3,4,20,'US','y']]},{'expiresAt':self.now+1e7},{'sources':[]}]
        for change in changes:
            with self.assertRaises(ValueError):f.validate(self.data|change)
    def test_atomic_replacement_invalidates_cache(self):
        self.assertEqual(self.lookup()['verdict'],'passed');new=copy.deepcopy(self.data);new['blocklist']['8.8.8.8']=4;f.save(new,self.path);self.assertEqual(self.lookup()['verdict'],'excluded')
    def test_failed_refresh_retains_previous_snapshot(self):
        original=self.path.read_bytes()
        def fail(url):raise TimeoutError()
        self.assertFalse(f.refresh(path=self.path,fetch=fail));self.assertEqual(original,self.path.read_bytes());self.assertEqual(self.lookup()['verdict'],'passed');self.assertEqual(self.lookup(now=self.now+601)['verdict'],'unknown')
    def test_default_free_mode_does_not_call_paid_service(self):
        with patch.dict(os.environ,{'CHENGLU_FREE_IP_DATA':str(self.path),'CHENGLU_IP_PROVIDER':'free','CHENGLU_IPQS_KEY_FILE':'not-read'}),patch('client_reputation.integration_config.secret',side_effect=AssertionError('paid key accessed')):
            self.assertEqual(client_reputation.lookup('8.8.8.8')['verdict'],'passed')
    def test_background_worker_updates_missing_data_without_request(self):
        import threading
        updated=threading.Event()
        with patch.object(f,'status',return_value={'configured':False}),patch.object(f,'refresh',side_effect=lambda: updated.set()) as refresh:
            stop=f.start_worker()
            try:self.assertTrue(updated.wait(2));refresh.assert_called_once()
            finally:stop.set()

    def test_parse_rejects_stale_and_truncated_download(self):
        asn=gzip.compress(b'1\t2\t1\tUS\tx\n');feed=b'# Last update: '+formatdate(self.now,usegmt=True).encode()+b'\n8.8.8.9\t3\n'
        with self.assertRaises(ValueError):f.parse_sources(asn,feed,formatdate(self.now,usegmt=True),self.now)
        with self.assertRaises(Exception):f.parse_sources(b'invalid',feed,None,self.now)

if __name__=='__main__':unittest.main()
