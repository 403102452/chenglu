#!/usr/bin/env python3
"""Isolated browser acceptance. No real account creation, mail, payments or user browser profile."""
import json,os,sys,tempfile,threading,time
from pathlib import Path
from urllib.parse import urlsplit
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
import server as app
import mailbox_jobs
import email_auth
from unittest.mock import patch
from playwright.sync_api import sync_playwright,expect

ADMIN_PASSWORD='UI-test-admin-98765'
CUSTOMER_PASSWORD='UI-test-customer-98765'
PLATFORM_PASSWORD='UI-TEST-LOGIN-ONLY'
OUTPUT=ROOT/'test-output'/'business-e2e'

def run():
    OUTPUT.mkdir(parents=True,exist_ok=True)
    report={'environment':'isolated temporary SQLite and browser contexts','external_actions':False,'steps':[],'screenshots':[]}
    errors=[];external=[];resource_failures=[]
    with tempfile.TemporaryDirectory(prefix='chenglu-ui-') as temp:
        folder=Path(temp);config=folder/'integrations.json'
        smtp_password=folder/'smtp-password';smtp_password.write_text('UI-SYNTHETIC-SMTP-PASSWORD');smtp_password.chmod(0o600)
        config.write_text(json.dumps({'auth_mail':{'enabled':True,'host':'smtp.example.test','port':465,'security':'ssl',
            'username':'sender@example.test','from_address':'sender@example.test','password_file':str(smtp_password),'daily_limit':100}}));config.chmod(0o600)
        os.environ['CHENGLU_INTEGRATIONS']=str(config)
        app.DATA=folder/'data';app.DB=app.DATA/'chenglu.sqlite3';app.initialize()
        with app.connect() as c:
            c.execute('INSERT INTO users VALUES(?,?,?,?,?)',('ui-admin','admin@example.test',app.password_hash(ADMIN_PASSWORD),'admin',app.now()))
            c.execute("UPDATE settings SET value='隔离验收用收款说明，不发生真实付款' WHERE key='paymentInstructions'")
        server=app.ApplicationServer(('127.0.0.1',0),app.Handler);port=server.server_address[1];origin=f'http://127.0.0.1:{port}'
        server.allowed_hosts={f'127.0.0.1:{port}'};worker=mailbox_jobs.Worker(app.connect,app.DATA);server.mailbox_worker=worker
        assert worker.start();thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        def step(name):report['steps'].append(name);print(name,flush=True)
        def post(page,path,action):
            with page.expect_response(lambda r:r.url==origin+path and r.request.method=='POST') as pending:action()
            response=pending.value;body=response.json()
            if response.status!=200:raise AssertionError(f'{path}: {response.status} {body.get("error", "request failed")}')
            return body
        def submit(page,path):
            result=post(page,path,lambda:page.locator('#portal-modal form [type=submit]').click())
            expect(page.locator('#portal-modal')).not_to_be_visible();return result
        def nav(page,view):page.locator(f'.side-nav [data-view="{view}"]').click()
        def refresh(page):
            page.locator('[data-action="refresh"]').click()
            expect(page.locator('#toast')).to_have_text('已更新')
        def shot(page,name):
            assert page.locator('[data-vault-secrets]').count()==0 or not page.locator('[data-vault-secrets]').is_visible()
            page.screenshot(path=str(OUTPUT/name),full_page=True);report['screenshots'].append(name)
        def inventory(page,ident,action,**fields):
            page.locator(f'[data-ops="inventory"][data-id="{ident}"]').click()
            form=page.locator('form[data-form="ops-inventory"]');form.locator('[name=action]').select_option(action)
            for key,value in dict(evidence='隔离验收：外部步骤以测试记录代替',**fields).items():form.locator(f'[name="{key}"]').fill(value)
            submit(page,'/api/admin/ops/account')
        browser=None;sent_mail=[]
        mail_patch=patch('email_auth.send_code',side_effect=lambda cfg,email,code,purpose:sent_mail.append({'email':email,'code':code,'purpose':purpose}))
        mail_patch.start()
        try:
            with sync_playwright() as pw:
                executable=os.environ.get('CHENGLU_TEST_BROWSER','/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge')
                options={'executable_path':executable} if Path(executable).is_file() else {}
                browser=pw.chromium.launch(headless=True,**options)
                admin_context=browser.new_context(viewport={'width':1440,'height':1000})
                customer_context=browser.new_context(viewport={'width':390,'height':844},is_mobile=True,has_touch=True)
                for context in (admin_context,customer_context):
                    context.on('response',lambda r:resource_failures.append({'path':urlsplit(r.url).path,'status':r.status}) if r.request.resource_type in ('script','stylesheet') and r.status>=400 else None)
                    def route(request):
                        if request.request.url.startswith(origin+'/'):request.continue_()
                        else:external.append(urlsplit(request.request.url).hostname);request.abort()
                    context.route('**/*',route)
                admin=admin_context.new_page();customer=customer_context.new_page()
                for page in (admin,customer):
                    page.set_default_timeout(10000);page.on('pageerror',lambda error:errors.append(str(error)))
                admin.goto(origin+'/admin.html')
                admin.locator('[name=email]').fill('admin@example.test');admin.locator('[name=password]').fill(ADMIN_PASSWORD)
                post(admin,'/api/login',lambda:admin.locator('form[data-form=auth] [type=submit]').click())
                expect(admin.locator('.side-nav')).to_be_visible();nav(admin,'supply')
                admin.locator('[data-ops=batch]').click();form=admin.locator('form[data-form=ops-batch]')
                form.locator('[name=domain]').fill('qa.example.test');form.locator('[name=count]').fill('1')
                form.locator('[name=product_id]').select_option('claude')
                batch=submit(admin,'/api/admin/ops/batches')['id']
                ident=admin.locator('[data-ops=inventory]').get_attribute('data-id')
                inventory(admin,ident,'mailbox_ready',provider_reference='UI-TEST-MAILBOX')
                with admin.expect_download() as pending:admin.locator(f'[data-registration-export="{batch}"]').click()
                tasks=folder/'jobs.json';pending.value.save_as(tasks);job=json.loads(tasks.read_text())['jobs'][0]
                job.update(outcome='registered',note='隔离验收：注册结果为测试记录，未联系第三方',registration_ip='192.0.2.55',registered_at='2026-12-02T03:25:31+08:00',credentials={'session_key':'UI_TEST_INTERNAL_SESSION','pickup_url':'https://mail.example.test/api/receive?key=UI_TEST_ONLY'})
                result_file=folder/'results.json';result_file.write_text(json.dumps({'format':1,'results':[job]}));result_file.chmod(0o600)
                admin.locator('[data-registration-import]').click();form=admin.locator('form[data-form=integration-import]')
                form.locator('[name=report]').set_input_files(result_file);form.locator('[name=password]').fill(ADMIN_PASSWORD);form.locator('[name=credentials_confirmed]').check()
                submit(admin,'/api/admin/registration/import')
                expect(admin.locator(f'[data-ops=inventory][data-id="{ident}"]')).to_have_text('审核会员权益')
                inventory(admin,ident,'platform_ready',expires_on='2099-01-01')
                admin.locator(f'[data-vault-edit="{ident}"]').click();form=admin.locator('form[data-form=vault-save]')
                form.locator('[name=platform_password]').fill(PLATFORM_PASSWORD);form.locator('[name=instructions]').fill('仅测试：使用所分配邮箱登录；不对应真实平台账号。')
                form.locator('[name=session_key]').fill('UI_TEST_INTERNAL_SESSION');form.locator('[name=password]').fill(ADMIN_PASSWORD);form.locator('[name=confirmed]').check()
                submit(admin,'/api/admin/accounts/credentials');step('后台批次、注册结果导入、会员审核及登录资料准备')
                admin.locator(f'[data-cost-action=payment][data-account="{ident}"]').click()
                form=admin.locator('form[data-form=cost-record]')
                expect(form.locator('[name=target]')).to_have_value('account:'+ident)
                form.locator('[name=supplier]').fill('UI TEST SUBSCRIPTION')
                form.locator('[name=currency]').select_option('USD');form.locator('[name=amount]').fill('20')
                form.locator('[name=paid_at]').fill('2026-12-02T12:00')
                form.locator('[name=reference]').fill('UI-TEST-SUPPLIER-PAYMENT')
                form.locator('[name=note]').fill('测试会员成本，未真实付款');form.locator('[name=confirmed]').check()
                purchase=submit(admin,'/api/admin/procurement')['id']
                nav(admin,'finance');expect(admin.locator('[data-cost-summary]')).to_contain_text('USD 20.00')
                admin.locator(f'[data-cost-action=refund][data-id="{purchase}"]').click()
                form=admin.locator('form[data-form=cost-record]')
                form.locator('[name=amount]').fill('5');form.locator('[name=reference]').fill('UI-TEST-SUPPLIER-REFUND')
                form.locator('[name=note]').fill('测试供应商退款，不影响客户余额');form.locator('[name=confirmed]').check()
                submit(admin,'/api/admin/procurement')
                expect(admin.locator('[data-cost-summary]')).to_contain_text('USD 15.00')
                admin.locator('[data-cost-summary] [data-cost-action=payment]').click()
                form=admin.locator('form[data-form=cost-record]');form.locator('[name=category]').select_option('hosting')
                form.locator('[name=supplier]').fill('UI TEST CORRECTION');form.locator('[name=amount]').fill('10')
                form.locator('[name=reference]').fill('UI-TEST-COST-CORRECTION');form.locator('[name=note]').fill('测试错误记录，随后作废')
                form.locator('[name=confirmed]').check();correction=submit(admin,'/api/admin/procurement')['id']
                admin.locator(f'[data-cost-action=void][data-id="{correction}"]').click()
                form=admin.locator('form[data-form=cost-void]');form.locator('[name=reason]').fill('测试纠错');form.locator('[name=confirmed]').check()
                submit(admin,'/api/admin/procurement/void')
                expect(admin.locator(f'[data-cost-record="{correction}"]')).to_contain_text('已作废')
                expect(admin.locator('[data-cost-summary]')).not_to_contain_text('CNY')
                cost_data=admin_context.request.get(origin+'/api/admin/procurement').json()
                assert cost_data['totals']==[{'currency':'USD','paid_cents':2000,'refunded_cents':500,'net_cents':1500}]
                assert cost_data['account_costs']==[{'account_id':ident,'currency':'USD','net_cents':1500}]
                report['supplier_costs']=cost_data['totals']
                shot(admin,'采购支出-桌面.png')
                admin.set_viewport_size({'width':390,'height':844})
                assert admin.locator('[data-cost-records] .mobile-money').evaluate('(t)=>t.scrollWidth<=t.clientWidth+1')
                assert admin.evaluate('document.documentElement.scrollWidth<=innerWidth+1')
                shot(admin,'采购支出-手机.png');admin.set_viewport_size({'width':1440,'height':1000})
                step('账号会员采购支出、供应商部分退款、记账纠错与多端汇总')
                customer.goto(origin+'/account.html?auth=register')
                customer.locator('[name=email]').fill('customer@example.test')
                post(customer,'/api/auth/code',lambda:customer.locator('[data-email-code]').click())
                expect(customer.locator('[data-email-code-status]')).to_contain_text('已交给发信服务')
                shot(customer,'客户注册验证-手机.png')
                customer.locator('[name=email_code]').fill(sent_mail[-1]['code']);customer.locator('[name=password]').fill(CUSTOMER_PASSWORD)
                post(customer,'/api/register',lambda:customer.locator('form[data-form=auth] [type=submit]').click())
                expect(customer.locator('.side-nav')).to_be_visible();nav(customer,'new');customer.locator('[data-shop-action=custom]').click()
                form=customer.locator('form[data-form=new-order]');form.locator('[name=products][value=claude]').check();form.locator('[name=notes]').fill('隔离验收订单')
                order=post(customer,'/api/orders',lambda:form.locator('[type=submit]').click())['id']
                nav(admin,'orders');refresh(admin);admin.locator(f'[data-order="{order}"]').click();admin.locator('[data-order-action=quote]').click()
                form=admin.locator('form[data-form=order-action]')
                for key,value in {'amount':'100','plan':'测试账号，人工核验后交付，不发生真实资金交易','payment_info':'隔离验收余额','valid_days':'7'}.items():form.locator(f'[name={key}]').fill(value)
                submit(admin,f'/api/admin/orders/{order}/action')
                refresh(customer);customer.locator('[data-order-action=accept_quote]').click();submit(customer,f'/api/orders/{order}/action')
                nav(customer,'wallet');expect(customer.get_by_role('heading',name='扫码充值')).to_have_count(0)
                customer.locator('[data-ops=topup]').click();form=customer.locator('form[data-form=ops-topup]')
                form.locator('[name=amount]').fill('200');form.locator('[name=payment_reference]').fill('UI-TEST-REFERENCE')
                topup=submit(customer,'/api/ops/topups')['id']
                nav(admin,'finance');refresh(admin);admin.locator(f'[data-ops=topup-review][data-id="{topup}"]').click()
                form=admin.locator('form[data-form=ops-topup-review]');form.locator('[name=receipt]').fill('UI-TEST-RECEIPT');form.locator('[name=note]').fill('测试记录，不涉及真实到账')
                submit(admin,'/api/admin/ops/topup')
                refresh(customer);shot(customer,'客户余额-手机.png')
                nav(customer,'orders');customer.locator(f'[data-order="{order}"]').click();customer.locator('[data-order-action=wallet_pay]').click();submit(customer,f'/api/orders/{order}/action')
                nav(admin,'orders');refresh(admin);admin.locator(f'[data-order="{order}"]').click();expect(admin.locator('[data-order-action=deliver]')).to_be_disabled()
                step('客户下单、确认方案、充值申请、人工入账、余额付款及未分配交付拦截')
                nav(admin,'supply');inventory(admin,ident,'assign',order_id=order)
                nav(admin,'orders');refresh(admin);admin.locator(f'[data-order="{order}"]').click();expect(admin.locator('[data-order-action=deliver]')).to_be_disabled()
                step('仅保存密码和会话资料仍不能完成一键登录交付')
                nav(admin,'supply');admin.locator(f'[data-vault-edit="{ident}"]').click();form=admin.locator('form[data-form=vault-save]')
                form.locator('[name=session_key]').fill('UI_TEST_INTERNAL_SESSION');form.locator('[name=client_login]').check();form.locator('[name=password]').fill(ADMIN_PASSWORD);form.locator('[name=confirmed]').check()
                submit(admin,'/api/admin/accounts/credentials')
                nav(admin,'orders');refresh(admin);admin.locator(f'[data-order="{order}"]').click();expect(admin.locator('[data-order-action=deliver]')).to_be_enabled()
                admin.locator('[data-order-action=deliver]').click();admin.locator('form[data-form=order-action] [name=delivery]').fill('测试交付：在澄路客户端点击一键登录，已核对测试有效期。')
                submit(admin,f'/api/admin/orders/{order}/action');shot(admin,'后台交付-桌面.png')
                refresh(customer);shot(customer,'客户交付-手机.png');nav(customer,'my-accounts')
                expect(customer.locator('[data-vault-reveal],[data-customer-login-mail],[data-account-login]')).to_have_count(0)
                customer.locator(f'[data-account-launch="{ident}"]').click();expect(customer.locator('#portal-modal')).to_contain_text('请打开澄路客户端');customer.locator('#close-modal').click()
                customer.evaluate('window.webkit={messageHandlers:{chengluAccountLogin:{postMessage:x=>window.lastLaunch=x}}}')
                customer.locator(f'[data-account-launch="{ident}"]').click();assert customer.evaluate('window.lastLaunch.account_id')==ident
                handoff=customer.evaluate("id=>api('/api/ops/accounts/launch/start',{id})",ident)
                native=pw.request.new_context(base_url=origin)
                response=native.post('/api/client/account-login/claim',data={'ticket':handoff['ticket']});assert response.status==200
                native_claim=response.json();native_headers={'Authorization':'Bearer '+native_claim['access_token']}
                assert native_claim['session_key']=='UI_TEST_INTERNAL_SESSION'
                assert native.post('/api/client/account-login/report',data={'state':'ready','verified_email':job['email']},headers=native_headers).status==200
                assert 'UI_TEST_INTERNAL_SESSION' not in customer.locator('body').inner_text()
                assert PLATFORM_PASSWORD not in customer.locator('body').inner_html()
                shot(customer,'我的账号-手机.png')
                nav(customer,'orders');customer.locator(f'[data-order="{order}"]').click();customer.locator('[data-order-action=confirm_receipt]').click();submit(customer,f'/api/orders/{order}/action')
                step('账号分配、一键登录配置、交付、客户单按钮、原生交接及确认收货')
                wallet=customer_context.request.get(origin+'/api/ops/wallet').json();orders=customer_context.request.get(origin+'/api/orders').json()['orders']
                assert wallet['balance_cents']==10000
                assert next(o for o in orders if o['id']==order)['status']=='completed'
                assert next(o for o in orders if o['id']==order)['payment_source']=='wallet'
                original_customer_id=customer_context.request.get(origin+'/api/me').json()['user']['id']
                recovery_context=browser.new_context(viewport={'width':390,'height':844},is_mobile=True,has_touch=True)
                recovery_context.route('**/*',route);recovery=recovery_context.new_page()
                recovery.on('pageerror',lambda error:errors.append(str(error)));recovery.set_default_timeout(10000)
                # Advance only the synthetic per-email resend cooldown, avoiding a real-time wait.
                with app.connect() as c:c.execute("DELETE FROM rate_limits WHERE key LIKE 'mail-code:minute:%'")
                recovery.goto(origin+'/account.html?auth=reset');recovery.locator('[name=email]').fill('customer@example.test')
                post(recovery,'/api/auth/code',lambda:recovery.locator('[data-email-code]').click())
                recovery.locator('[name=email_code]').fill(sent_mail[-1]['code'])
                recovery.locator('[name=password]').fill(CUSTOMER_PASSWORD+'-reset')
                post(recovery,'/api/auth/reset',lambda:recovery.locator('form[data-form=auth-reset] [type=submit]').click())
                expect(recovery.locator('form[data-form=auth]')).to_be_visible()
                assert customer_context.request.get(origin+'/api/orders').status==401
                recovery.locator('[name=email]').fill('customer@example.test');recovery.locator('[name=password]').fill(CUSTOMER_PASSWORD+'-reset')
                post(recovery,'/api/login',lambda:recovery.locator('form[data-form=auth] [type=submit]').click())
                expect(recovery.locator('.side-nav')).to_be_visible();customer=recovery;customer_context=recovery_context
                assert customer_context.request.get(origin+'/api/me').json()['user']['id']==original_customer_id
                assert customer_context.request.get(origin+'/api/ops/wallet').json()['balance_cents']==10000
                nav(customer,'my-accounts');expect(customer.locator(f'[data-account-launch="{ident}"]')).to_be_visible()
                expect(customer.locator('[data-vault-reveal],[data-customer-login-mail]')).to_have_count(0)
                assert native.post('/api/client/account-login/status',data={},headers=native_headers).status==403
                native.dispose()
                nav(customer,'orders');customer.locator(f'[data-order="{order}"]').click()
                step('邮箱验证注册、忘记密码、旧会话失效，原客户余额订单及已购账号保持可用')
                customer.locator('[data-order-action=request_refund]').click()
                expect(customer.locator('#portal-modal')).to_contain_text('退回澄路余额')
                customer.locator('form[data-form=order-action] [name=reason]').fill('隔离验收：验证订单退款去向')
                submit(customer,f'/api/orders/{order}/action')
                nav(admin,'supply');inventory(admin,ident,'revoke')
                nav(admin,'orders');refresh(admin);admin.locator(f'[data-order="{order}"]').click();admin.locator('[data-order-action=refund]').click()
                expect(admin.locator('#portal-modal')).to_contain_text('退回客户站内余额')
                expect(admin.locator('#portal-modal [name=refund_reference]')).to_have_count(0)
                submit(admin,f'/api/admin/orders/{order}/action')
                nav(customer,'wallet');refresh(customer)
                assert customer_context.request.get(origin+'/api/ops/wallet').json()['balance_cents']==20000
                customer.locator('[data-ops=withdrawal]').click();form=customer.locator('form[data-form=ops-withdrawal]')
                form.locator('[name=amount]').fill('50');form.locator('[name=note]').fill('隔离验收：只登记测试退款，不发生真实汇款')
                withdrawal=submit(customer,'/api/ops/withdrawals')['id']
                nav(admin,'finance');refresh(admin);admin.locator(f'[data-ops=withdrawal-review][data-id="{withdrawal}"]').click()
                form=admin.locator('form[data-form=ops-withdrawal-review]');form.locator('[name=receipt]').fill('UI-TEST-REFUND-RECEIPT');form.locator('[name=note]').fill('测试退款登记，未调用外部渠道')
                submit(admin,'/api/admin/ops/withdrawal')
                nav(customer,'wallet');refresh(customer);shot(customer,'退款与余额流水-手机.png')
                wallet=customer_context.request.get(origin+'/api/ops/wallet').json();orders=customer_context.request.get(origin+'/api/orders').json()['orders']
                assert wallet['balance_cents']==15000
                assert next(o for o in orders if o['id']==order)['status']=='refunded'
                assert next(w for w in wallet['withdrawals'] if w['id']==withdrawal)['status']=='refunded'
                report['final_state']={'order':'refunded','wallet_balance_cents':15000,'topup_cents':20000,'purchase_cents':10000,'order_refund_cents':10000,'withdrawal_cents':5000}
                step('账号回收、订单退款回站内余额、余额退款冻结与完成登记')
                assert customer.locator('.mobile-money').count()==3
                assert customer.locator('.mobile-money').evaluate_all('(tables)=>tables.every(t=>t.scrollWidth<=t.clientWidth+1)')
                expect(customer.locator('.mobile-money').first).to_contain_text('余额退款已完成')
                for page in (admin,customer):
                    for view in (('overview','orders','supply','finance') if page is admin else ('overview','orders','wallet','my-accounts')):
                        nav(page,view)
                        assert page.evaluate('document.documentElement.scrollWidth <= innerWidth + 1'),f'horizontal overflow: {view}'
                # Historical synthetic corrections keep totals unchanged while
                # making the original active purchase fall beyond the first page.
                with app.connect() as c:
                    for index in range(201):
                        synthetic='UI-PAGE-'+str(index)
                        c.execute('''INSERT INTO supplier_expenses SELECT ?,kind,parent_id,category,supplier,currency,
                          amount_cents,account_id,batch_id,?,?,paid_at,note,actor_id,created_at,?,payload_hash
                          FROM supplier_expenses WHERE id=?''',(synthetic,synthetic,synthetic,synthetic,correction))
                        c.execute('INSERT INTO supplier_expense_voids VALUES(?,?,?,?)',(synthetic,'历史分页测试','ui-admin',app.now()))
                nav(admin,'finance');refresh(admin)
                expect(admin.locator(f'[data-cost-record="{purchase}"]')).to_have_count(0)
                admin.locator('[data-cost-more]').click()
                expect(admin.locator(f'[data-cost-record="{purchase}"]')).to_be_visible()
                expect(admin.locator('[data-cost-more]')).to_have_count(0)
                expect(admin.locator('[data-cost-summary]')).to_contain_text('USD 15.00')
                step('采购历史超过 200 条仍可加载早期记录，汇总不随分页变化')
                config.write_text('{}')
                unavailable_context=browser.new_context(viewport={'width':390,'height':844})
                unavailable_context.route('**/*',route);unavailable=unavailable_context.new_page()
                unavailable.on('pageerror',lambda error:errors.append(str(error)))
                unavailable.goto(origin+'/account.html?auth=reset')
                expect(unavailable.locator('form[data-form=auth-reset] [type=submit]')).to_be_disabled()
                expect(unavailable.locator('form[data-form=auth-reset] [data-email-code]')).to_be_disabled()
                expect(unavailable.locator('form[data-form=auth-reset] .form-error')).to_contain_text('邮件恢复暂不可用')
                unavailable.goto(origin+'/account.html?auth=register')
                expect(unavailable.locator('form[data-form=auth] [type=submit]')).to_be_enabled()
                expect(unavailable.locator('.verification-note')).to_contain_text('本地预览模式')
                with patch.dict(os.environ,{'CHENGLU_PRODUCTION':'1'}):
                    unavailable.reload()
                    expect(unavailable.locator('form[data-form=auth] [type=submit]')).to_be_disabled()
                    expect(unavailable.locator('form[data-form=auth] .form-error')).to_contain_text('暂不能创建账户')
                step('未接通邮件时恢复入口停用；本地免验证显式提示，生产注册关闭')
                assert not errors,errors
                report['page_errors']=errors;report['external_requests_blocked']=sorted(set(external));report['passed']=True
                browser.close();browser=None
        finally:
            server.shutdown();worker.stop();server.server_close();thread.join(timeout=5)
            mail_patch.stop()
            report['page_errors']=errors;report['resource_failures']=resource_failures
            (OUTPUT/'result.json').write_text(json.dumps(report,ensure_ascii=False,indent=2))
    print(json.dumps({'passed':report.get('passed',False),'report':str(OUTPUT/'result.json')},ensure_ascii=False))

if __name__=='__main__':run()
