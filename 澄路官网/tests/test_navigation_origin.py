"""External page links must work without weakening API/host/CSRF boundaries."""
import importlib.util
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path

spec=importlib.util.spec_from_file_location('navigation_app',Path(__file__).resolve().parents[1]/'server.py')
app=importlib.util.module_from_spec(spec);spec.loader.exec_module(app)

class NavigationOrigin(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server=app.ThreadingHTTPServer(('127.0.0.1',0),app.Handler)
        cls.host='127.0.0.1:'+str(cls.server.server_address[1])
        cls.base='http://'+cls.host
        cls.server.allowed_hosts={cls.host}
        cls.thread=threading.Thread(target=cls.server.serve_forever,daemon=True);cls.thread.start()
        cls.opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown();cls.server.server_close();cls.thread.join()
    def request(self,path='/',method='GET',**headers):
        h={'Sec-Fetch-Site':'cross-site','Sec-Fetch-Mode':'navigate','Sec-Fetch-Dest':'document'}
        h.update(headers)
        req=urllib.request.Request(self.base+path,method=method,headers=h)
        try:r=self.opener.open(req,timeout=5)
        except urllib.error.HTTPError as e:r=e
        with r:return r.status,r.headers,r.read()
    def test_external_document_links(self):
        for path in ['/','/index.html','/admin.html','/account.html','/client-login.html','/account.html?auth=register']:
            with self.subTest(path=path):
                status,headers,body=self.request(path)
                self.assertEqual(status,200)
                self.assertIn('text/html',headers['Content-Type'])
                self.assertEqual(headers['X-Frame-Options'],'DENY')
                self.assertGreater(len(body),100)
    def test_api_and_mutations_cannot_use_navigation_exception(self):
        for path,method in [('/api/me','GET'),('/api/admin/overview','GET'),('/api/login','POST'),('/api/orders','POST'),('/admin.html','POST')]:
            with self.subTest(path=path,method=method):self.assertEqual(self.request(path,method)[0],403)
    def test_frames_fetches_and_static_subresources_stay_blocked(self):
        for headers in [{'Sec-Fetch-Dest':'iframe'},{'Sec-Fetch-Mode':'cors'},{'Sec-Fetch-Mode':'no-cors','Sec-Fetch-Dest':'script'},{'Sec-Fetch-Dest':''}]:
            with self.subTest(headers=headers):self.assertEqual(self.request(**headers)[0],403)
        self.assertEqual(self.request('/portal.js')[0],403)
    def test_host_and_explicit_origin_checks_still_apply(self):
        self.assertEqual(self.request(Host='evil.example')[0],403)
        self.assertEqual(self.request(Origin='https://evil.example')[0],403)
    def test_ordinary_navigation_and_same_origin_assets(self):
        self.assertEqual(self.request(**{'Sec-Fetch-Site':'none'})[0],200)
        self.assertEqual(self.request('/portal.js',**{'Sec-Fetch-Site':'same-origin','Sec-Fetch-Mode':'no-cors','Sec-Fetch-Dest':'script'})[0],200)

if __name__=='__main__':unittest.main(verbosity=2)
