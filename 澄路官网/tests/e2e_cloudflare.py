"""Synthetic UI and registration-runner acceptance, isolated from live data and providers."""
import json,os,sys,tempfile,threading,time
from pathlib import Path
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
import server as app,mailbox_jobs,pickup,mail_diagnostics
from scripts import register_accounts as runner
from playwright.sync_api import sync_playwright,expect

def run():
    output=ROOT/'test-output/cloudflare-e2e';output.mkdir(parents=True,exist_ok=True)
    errors=[];steps=[]
    with tempfile.TemporaryDirectory() as d:
        folder=Path(d);key=folder/'key';key.write_text('TEST_ONLY');key.chmod(0o600)
        config={'mail':{'provider':'cloudflare','domain':'example.com','zone_id':'a'*32,'api_key_file':str(key),'forward_to':'owner@gmail.com'},'pickup':{'imap_host':'imap.gmail.com','forwarded':{'domain':'example.com','login_address':'owner@gmail.com','password_file':str(key),'allowed_senders':{'claude':['login@mail.example.test']}}}}
        configpath=folder/'config.json';configpath.write_text(json.dumps(config));os.environ['CHENGLU_INTEGRATIONS']=str(configpath)
        app.DATA=folder/'data';app.DB=app.DATA/'qa.sqlite3';app.initialize()
        password='UI-TEST-ADMIN-12345'
        with app.connect() as c:c.execute('INSERT INTO users VALUES(?,?,?,?,?)',('qa-admin','admin@example.test',app.password_hash(password),'admin',app.now()))
        http=app.ApplicationServer(('127.0.0.1',0),app.Handler);port=http.server_address[1];origin=f'http://127.0.0.1:{port}';http.allowed_hosts={f'127.0.0.1:{port}'}
        class Provider:
            kind='cloudflare'
            def __init__(self,*args):pass
            def domain(self,d):return {'activated_at':True,'can_receive':True}
            def ensure_address(self,d,l,n):return {'address':l+'@'+d,'name':n}
        worker=mailbox_jobs.Worker(app.connect,app.DATA,Provider,0);http.mailbox_worker=worker;worker.start()
        thread=threading.Thread(target=http.serve_forever,daemon=True);thread.start()
        try:
            with sync_playwright() as pw:
                browser=pw.chromium.launch(headless=True,executable_path='/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge')
                context=browser.new_context(viewport={'width':1440,'height':1000});page=context.new_page();page.on('pageerror',lambda e:errors.append(str(e)))
                context.route('**/*',lambda route:route.continue_() if route.request.url.startswith(origin+'/') else route.abort())
                page.goto(origin+'/admin.html');page.locator('[name=email]').fill('admin@example.test');page.locator('[name=password]').fill(password);page.locator('form[data-form=auth] [type=submit]').click()
                page.locator('.side-nav [data-view=supply]').click();page.locator('[data-ops=batch]').click()
                form=page.locator('form[data-form=ops-batch]');expect(form.locator('[name=domain]')).to_have_value('example.com');form.locator('[name=count]').fill('2');form.locator('[name=product_id]').select_option('claude');form.locator('[type=submit]').click();expect(page.locator('#portal-modal')).not_to_be_visible()
                page.locator('[data-mailbox-start]').first.click();expect(page.locator('#portal-modal')).to_contain_text('Cloudflare');page.locator('[name=confirm_routing]').check();page.locator('form[data-form=mailbox-start] [type=submit]').click()
                expect(page.locator('[data-registration-record]')).to_have_count(2,timeout=15000);steps.append('batch catch-all preparation via UI')
                first=page.locator('[data-registration-record]').first;account=first.get_attribute('data-registration-record');first.click()
                form=page.locator('form[data-form=registration-record]');form.locator('[name=outcome]').select_option('registered');form.locator('[name=registration_ip]').fill('192.0.2.45');form.locator('[name=registered_at]').fill('2026-12-02T03:25:31+08:00');form.locator('[name=note]').fill('隔离测试注册结果');form.locator('[name=session_key]').fill('SYNTHETIC_SESSION_ONLY');form.locator('[name=password]').fill(password);form.locator('[name=credentials_confirmed]').check();form.locator('[type=submit]').click()
                expect(page.locator('#portal-modal')).not_to_be_visible();expect(page.locator('[data-registration-table]')).to_contain_text('192.0.2.45');expect(page.locator('body')).not_to_contain_text('SYNTHETIC_SESSION_ONLY');steps.append('result form saves encrypted session and IP/time')
                page.locator('[data-vault-edit="'+account+'"]').click();expect(page.locator('[data-forwarded-delivery-note]')).to_contain_text('没有独立邮箱密码');page.locator('#close-modal').click();steps.append('forwarded address delivery explains missing customer login path')
                page.locator('[data-registration-filter]').select_option('registered');expect(page.locator('.registration-table tbody tr')).to_have_count(1)
                page.locator('[data-registration-search]').fill('nomatch');expect(page.locator('[data-registration-table]')).to_contain_text('暂无匹配');page.locator('[data-registration-search]').fill('');steps.append('result filters')
                page.screenshot(path=str(output/'注册结果-桌面.png'),full_page=True)
                page.set_viewport_size({'width':390,'height':844});page.screenshot(path=str(output/'注册结果-手机.png'),full_page=True)
                assert page.evaluate('document.documentElement.scrollWidth <= window.innerWidth+1');steps.append('mobile no horizontal overflow')
                # Diagnostics uses the real authenticated endpoint with a synthetic pending zone.
                class PendingZone:
                    def __init__(self,*args):self.base='test'
                    def request(self,path):return {'result':{'name':'example.com','status':'pending'}}
                diagnostic_config=json.loads(json.dumps(config));diagnostic_config['pickup']['forwarded']['password_file']=str(folder/'absent-password');diagnostic_config['pickup']['forwarded']['allowed_senders']={'claude':[]}
                configpath.write_text(json.dumps(diagnostic_config));mail_diagnostics._last=None
                page.set_viewport_size({'width':1440,'height':1000});page.locator('.side-nav [data-view=integrations]').click()
                with patch.object(mail_diagnostics,'Cloudflare',PendingZone),patch.object(mail_diagnostics.imaplib,'IMAP4_SSL',side_effect=AssertionError('No credential means no IMAP call')):
                    page.locator('[data-mail-connection-check]').click();expect(page.locator('body')).to_contain_text('Cloudflare 域名尚未激活')
                    expect(page.locator('body')).to_contain_text('程序收信凭据或目标配置尚未接通')
                    expect(page.locator('body')).to_contain_text('尚未登记实际官方邮件的完整发件地址')
                expect(page.locator('body')).not_to_contain_text('TEST_ONLY');page.screenshot(path=str(output/'收信检查-桌面.png'),full_page=True)
                page.set_viewport_size({'width':390,'height':844});assert page.evaluate('document.documentElement.scrollWidth <= window.innerWidth+1')
                page.screenshot(path=str(output/'收信检查-手机.png'),full_page=False);steps.append('admin connection diagnostics shows pending states without reading mail')
                configpath.write_text(json.dumps(config))
                # Verify automatic result upload uses the real local auth/import boundary.
                with app.connect() as c:
                    a=c.execute("SELECT * FROM account_inventory WHERE status='platform_pending' LIMIT 1").fetchone();batch=a['batch_id']
                export=page.evaluate("async batch => {const r=await api('/api/admin/registration/export',{batch_id:batch});return r}",batch)
                job=export['jobs'][0];private=folder/'admin-password';private.write_text(password);private.chmod(0o600)
                report=dict(job,outcome='registered',note='隔离执行环境报告',registration_ip='192.0.2.50',registered_at='2026-12-02T04:00:00+08:00',credentials={'session_key':'SECOND_SYNTHETIC_ONLY'})
                settings={'portal':{'base_url':origin,'email':'admin@example.test','password_file':str(private)}}
                runner.submit_results([report],settings);runner.submit_results([report],settings)
                with app.connect() as c:assert c.execute('SELECT status FROM account_inventory WHERE id=?',(job['account_id'],)).fetchone()[0]=='registered_pending_subscription'
                steps.append('authenticated idempotent automatic result upload')
                # Exercise the auto runner only against intercepted synthetic official-page fixtures.
                auto=browser.new_context();auto.route('**/*',lambda route:route.fulfill(status=200,content_type='text/html',body='<body>Verify you are human<input type="checkbox"></body>'))
                tab=auto.new_page();tab.goto('https://claude.ai/')
                assert runner.automatic_steps(tab,auto,job,{},10)[0]=='needs_action';steps.append('human challenge stops without bypass')
                auto.unroute('**/*');auto.route('**/*',lambda route:route.fulfill(status=200,content_type='text/html',body=f'<body><p>{job["email"]}</p><div contenteditable="true"></div></body>'))
                auto.add_cookies([{'name':'sessionKey','value':'SYNTHETIC_SESSION','url':'https://claude.ai/','secure':True}]);tab.goto('https://claude.ai/')
                assert runner.automatic_steps(tab,auto,job,{},10)[0]=='registered';steps.append('success requires matching email and session and chat UI')
                auto.close();browser.close()
        finally:worker.stop();http.shutdown();http.server_close()
    assert not errors,errors
    report={'passed':True,'external_services_called':False,'real_registration_verified':False,'steps':steps,'page_errors':errors}
    (output/'result.json').write_text(json.dumps(report,ensure_ascii=False,indent=2));print(json.dumps(report,ensure_ascii=False,indent=2))
if __name__=='__main__':run()
