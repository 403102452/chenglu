import configparser,json,os,socket,subprocess,sys,tempfile,time,unittest,urllib.request,urllib.error
from pathlib import Path
import test_workflow
from scripts import prepare_deployment
import runtime_config

class Deployment(unittest.TestCase):
    def test_01_release_allowlist_and_private_permissions(self):
        with tempfile.TemporaryDirectory() as folder:
            output=Path(folder)/'release'
            result=prepare_deployment.build(output,'shop.example.com',1001,1001)
            self.assertFalse(result['live_data_included'])
            manifest=json.loads((output/'release-manifest.json').read_text())
            self.assertTrue(manifest['files'])
            for relative in manifest['files']:
                self.assertNotIn('.data',relative);self.assertNotIn('.secrets',relative)
                self.assertNotIn('integrations.local.json',relative)
                if relative.endswith('.py'):compile((output/relative).read_bytes(),relative,'exec')
            self.assertEqual(list((output/'runtime/data').iterdir()),[])
            self.assertEqual((output/'runtime/private/integrations.json').stat().st_mode&0o777,0o600)
            self.assertEqual((output/'.env').stat().st_mode&0o777,0o600)
            self.assertNotIn('playwright',(output/'app/requirements-runtime.txt').read_text())
            for item in ('scripts/email_domain.py','integrations.example.json','接入配置指南.md','email_auth.py','customer_login_mail.py','procurement.py','cloudflare_mail.py','service_lifecycle.py','ops_runtime.py','dist/service-lifecycle-ui.js','scripts/operate.py','dist/auth-mail-ui.js','dist/procurement-ui.js'):
                self.assertIn('app/'+item,manifest['files'])
            config=json.loads((output/'app/integrations.example.json').read_text())
            self.assertFalse(config['auth_mail']['enabled']);self.assertEqual(config['auth_mail']['username'],'resend');self.assertFalse(config['pickup']['customer_login_enabled'])
            with self.assertRaises(ValueError):prepare_deployment.build(output,'shop.example.com',1001,1001)
            self.assertTrue((output/'release-manifest.json').is_file())

    def test_native_login_and_replacement_modules_import_from_release(self):
        with tempfile.TemporaryDirectory() as folder:
            output=Path(folder)/'release';prepare_deployment.build(output,'shop.example.com',1001,1001)
            release=output/'app'
            for name in ('client_forwarded_mail.py','account_replacement.py','claude_refunds.py','dist/claude-refunds-ui.js'):
                self.assertTrue((release/name).is_file())
            command="import sys,pathlib;sys.path.insert(0,sys.argv[1]);import client_login,client_forwarded_mail,account_replacement,claude_refunds;assert all(pathlib.Path(m.__file__).parent==pathlib.Path(sys.argv[1]) for m in (client_login,client_forwarded_mail,account_replacement,claude_refunds))"
            result=subprocess.run([sys.executable,'-I','-B','-c',command,str(release)],cwd=folder,capture_output=True,text=True,timeout=10)
            self.assertEqual(result.returncode,0,result.stderr)

    def test_02_production_rejects_insecure_or_ambiguous_configuration(self):
        for hostname in ('localhost','127.0.0.1','https://shop.example.com','*.example.com','shop.example.com\nEVIL=1','shop.local'):
            with self.assertRaises(runtime_config.RuntimeConfigError):runtime_config.domain(hostname)
        with tempfile.TemporaryDirectory() as folder:
            config=Path(folder)/'integrations.json';config.write_text('{}');config.chmod(0o600)
            env={'CHENGLU_PRODUCTION':'1','CHENGLU_SECURE_COOKIE':'1','CHENGLU_ALLOWED_HOSTS':'shop.example.com,shop.example.com:443','CHENGLU_DATA_DIR':folder,'CHENGLU_INTEGRATIONS':str(config)}
            runtime_config.validate(env)
            for field,value in [('CHENGLU_SECURE_COOKIE','0'),('CHENGLU_ALLOWED_HOSTS',''),('CHENGLU_DATA_DIR','relative')]:
                with self.assertRaises(runtime_config.RuntimeConfigError):runtime_config.validate(dict(env,**{field:value}))
            config.chmod(0o644)
            with self.assertRaises(runtime_config.RuntimeConfigError):runtime_config.validate(env)

    def test_05_existing_proxy_and_native_service_share_validated_port(self):
        with tempfile.TemporaryDirectory() as folder:
            target=Path(folder)/'release'
            prepare_deployment.build(target,'shop.example.com',1001,1001,app_port=19478)
            nginx=(target/'nginx-https.conf').read_text()
            self.assertIn('server_name shop.example.com;',nginx)
            self.assertIn('proxy_pass http://127.0.0.1:19478;',nginx)
            self.assertNotIn('__DOMAIN__',nginx);self.assertNotIn('__PORT__',nginx)
            self.assertNotIn('default_server',nginx)
            unit=configparser.ConfigParser(interpolation=None,strict=False);unit.read(target/'chenglu.service')
            self.assertEqual(unit['Service']['User'],'chenglu')
            self.assertIn('--host 127.0.0.1 --port 19478',unit['Service']['ExecStart'])
            self.assertEqual(unit['Service']['ReadWritePaths'],'/srv/chenglu/runtime/data')
            self.assertIn('CHENGLU_APP_PORT=19478',(target/'.env').read_text())
            self.assertEqual((target/'service.env').stat().st_mode&0o777,0o600)
            for port in (80,65536,True,'19478;evil'):
                with self.assertRaises(ValueError):prepare_deployment.build(Path(folder)/'invalid','shop.example.com',1001,1001,app_port=port)
            self.assertFalse((Path(folder)/'invalid').exists())

    def test_03_http_thread_limit_returns_retry_without_dispatch(self):
        server=test_workflow.app.ApplicationServer(('127.0.0.1',0),test_workflow.app.Handler)
        first,second=socket.socketpair();second.settimeout(2)
        try:
            for _ in range(32):self.assertTrue(server.request_slots.acquire(blocking=False))
            server.process_request(first,('127.0.0.1',0))
            reply=second.recv(1024)
            self.assertIn(b'503 Service Unavailable',reply);self.assertIn(b'Retry-After: 2',reply)
        finally:
            second.close();first.close()
            for _ in range(32):server.request_slots.release()
            server.server_close()

    def test_04_real_process_health_production_origin_and_sigterm(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder);config=root/'integrations.json';config.write_text('{}');config.chmod(0o600)
            with socket.socket() as probe:probe.bind(('127.0.0.1',0));port=probe.getsockname()[1]
            env=dict(os.environ,CHENGLU_DATA_DIR=str(root/'data'),CHENGLU_INTEGRATIONS=str(config),CHENGLU_PRODUCTION='1',CHENGLU_SECURE_COOKIE='1',CHENGLU_ALLOWED_HOSTS='shop.example.com',PYTHONDONTWRITEBYTECODE='1')
            process=subprocess.Popen([sys.executable,str(prepare_deployment.ROOT/'server.py'),'--port',str(port)],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            url='http://127.0.0.1:'+str(port)+'/healthz'
            def request(headers=None):
                req=urllib.request.Request(url,headers=headers or {})
                try:
                    with urllib.request.urlopen(req,timeout=2) as response:return response.status,json.load(response)
                except urllib.error.HTTPError as error:return error.code,json.load(error)
            try:
                deadline=time.monotonic()+10
                while True:
                    if process.poll() is not None:self.fail('isolated server exited before readiness')
                    try:
                        if request()==(200,{'ok':True}):break
                    except OSError:pass
                    if time.monotonic()>deadline:self.fail('isolated server did not become healthy')
                    time.sleep(.1)
                self.assertEqual(request({'Host':'shop.example.com','Origin':'http://shop.example.com'})[0],403)
                self.assertEqual(request({'Host':'shop.example.com','Origin':'https://shop.example.com'}),(200,{'ok':True}))
                self.assertEqual(request({'Host':'attacker.example.com'})[0],403)
                key=root/'data/account-vault.key';held=key.with_suffix('.held');key.rename(held)
                try:self.assertEqual(request(),(503,{'ok':False}))
                finally:held.rename(key)
                self.assertEqual(request(),(200,{'ok':True}))
                process.terminate();stdout,stderr=process.communicate(timeout=10)
                self.assertEqual(process.returncode,0)
                self.assertNotIn(b'Traceback',stderr)
                self.assertNotIn(b'password',stdout.lower())
            finally:
                if process.poll() is None:process.kill()
                process.communicate(timeout=5)

    def test_06_packaged_source_boots_with_isolated_production_settings(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder);release=root/'release'
            prepare_deployment.build(release,'shop.example.com',1001,1001)
            # Runtime state is deliberately outside the deliverable source tree.
            config=root/'integrations.json';config.write_text('{}');config.chmod(0o600)
            with socket.socket() as probe:probe.bind(('127.0.0.1',0));port=probe.getsockname()[1]
            env=dict(os.environ,CHENGLU_DATA_DIR=str(root/'test-data'),CHENGLU_INTEGRATIONS=str(config),
                     CHENGLU_PRODUCTION='1',CHENGLU_SECURE_COOKIE='1',CHENGLU_ALLOWED_HOSTS='shop.example.com',
                     PYTHONDONTWRITEBYTECODE='1',PYTHONPATH='')
            seed="import server as a; a.initialize(); c=a.connect(); c.execute('INSERT INTO users VALUES(?,?,?,?,?)',('release-test','release@example.test',a.password_hash('RELEASE-TEST-ONLY-123'),'admin',a.now())); c.commit(); c.close()"
            subprocess.run([sys.executable,'-c',seed],cwd=release/'app',env=env,check=True,capture_output=True,timeout=15)
            process=subprocess.Popen([sys.executable,'server.py','--port',str(port)],cwd=release/'app',env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            def request(path,data=None,cookie=None):
                headers={'Host':'shop.example.com','Origin':'https://shop.example.com'}
                if data is not None:headers['Content-Type']='application/json'
                if cookie:headers['Cookie']=cookie
                req=urllib.request.Request(f'http://127.0.0.1:{port}'+path,headers=headers,data=json.dumps(data).encode() if data is not None else None)
                try:
                    with urllib.request.urlopen(req,timeout=3) as r:return r.status,r.read(),r.headers
                except urllib.error.HTTPError as r:return r.code,r.read(),r.headers
            try:
                deadline=time.monotonic()+10
                while True:
                    if process.poll() is not None:self.fail('packaged application exited before startup')
                    try:
                        if request('/healthz')[0]==200:break
                    except OSError:pass
                    if time.monotonic()>deadline:self.fail('packaged application startup timed out')
                    time.sleep(.1)
                for path in ('/','/admin.html','/account.html','/auth-mail-ui.js','/procurement-ui.js','/account-login-admin.js'):
                    self.assertEqual(request(path)[0],200,path)
                import re
                html=request('/admin.html')[1].decode()
                for src in re.findall(r'<script[^>]+src=["\']([^"\']+)',html):
                    code,body,headers=request('/'+src.lstrip('/'))
                    self.assertEqual(code,200,src)
                    self.assertIn('javascript',headers.get('Content-Type',''),src)
                self.assertFalse(json.loads(request('/api/auth/options')[1])['registration_available'])
                self.assertEqual(request('/api/admin/procurement')[0],401)
                code,body,headers=request('/api/login',{'email':'release@example.test','password':'RELEASE-TEST-ONLY-123'})
                self.assertEqual(code,200);cookie=headers['Set-Cookie']
                for flag in ('Secure','HttpOnly','SameSite=Strict'):self.assertIn(flag,cookie)
                code,body,_=request('/api/admin/procurement',cookie=cookie.split(';',1)[0])
                self.assertEqual(code,200);self.assertEqual(json.loads(body)['expenses'],[])
                code,body,_=request('/api/admin/account-login-attempts',cookie=cookie.split(';',1)[0]);self.assertEqual(code,200);self.assertEqual(json.loads(body)['attempts'],[])
                self.assertEqual(request('/integrations.example.json')[0],404)
                self.assertEqual(request('/scripts/email_domain.py')[0],404)
                self.assertEqual(list((release/'runtime/data').iterdir()),[])
                process.terminate();stdout,stderr=process.communicate(timeout=10)
                self.assertEqual(process.returncode,0);self.assertNotIn(b'Traceback',stderr)
                self.assertNotIn(b'RELEASE-TEST-ONLY',stdout+stderr)
            finally:
                if process.poll() is None:process.kill()
                process.communicate(timeout=5)

if __name__=='__main__':unittest.main(verbosity=2)
