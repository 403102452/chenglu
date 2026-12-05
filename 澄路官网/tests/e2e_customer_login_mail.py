"""Synthetic one-click customer UI and official-login DOM fixtures; no external services."""
import json,sys,time
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path[:0]=[str(ROOT),str(ROOT/'tests')]
from test_customer_login_mail import CustomerLoginMail
from playwright.sync_api import sync_playwright,expect

def run():
    output=ROOT/'test-output/customer-account-launch';output.mkdir(parents=True,exist_ok=True)
    steps=[];errors=[];CustomerLoginMail.setUpClass();fixture=CustomerLoginMail('test_owner_session_reauth_and_no_secret_leaks')
    try:
        fixture.setUp()
        with sync_playwright() as pw:
            browser=pw.chromium.launch(headless=True,executable_path='/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge')
            context=browser.new_context(viewport={'width':1440,'height':1000});page=context.new_page();page.on('pageerror',lambda e:errors.append(str(e)))
            context.route('**/*',lambda route:route.continue_() if route.request.url.startswith(fixture.base+'/') else route.abort())
            page.goto(fixture.base+'/admin.html');page.locator('[name=email]').fill('admin@example.test');page.locator('[name=password]').fill('Test-admin-93751');page.locator('form[data-form=auth] [type=submit]').click()
            page.locator('.side-nav [data-view=supply]').click();page.locator('[data-vault-edit]').click();expect(page.locator('[name=email_login]')).to_be_checked();expect(page.locator('[name=client_login]')).to_be_checked();page.locator('#close-modal').click();steps.append('admin account-specific automatic login controls visible')
            token=fixture.token();fixture.native_call('report',token,{'state':'needs_operator','reason':'verification_required'})
            page.reload();page.locator('.side-nav [data-view=supply]').click();expect(page.locator('body')).to_contain_text('官方要求进一步验证');steps.append('login failure appears in admin task list')
            page.locator('[data-action=logout]').click()
            page.goto(fixture.base+'/account.html');page.locator('[name=email]').fill('customer@example.test');page.locator('[name=password]').fill('Test-customer-93751');page.locator('form[data-form=auth] [type=submit]').click()
            page.locator('.side-nav [data-view=my-accounts]').click()
            expect(page.locator('[data-account-launch]')).to_have_count(1)
            expect(page.locator('[data-customer-login-mail],[data-vault-reveal],[data-account-login]')).to_have_count(0)
            page.locator('[data-account-launch]').click();expect(page.locator('#portal-modal')).to_contain_text('请打开澄路客户端');page.locator('#close-modal').click();steps.append('customer sees one button, ordinary browser directs to client without codes')
            page.evaluate('window.webkit={messageHandlers:{chengluAccountLogin:{postMessage:x=>window.lastLaunch=x}}}')
            page.locator('[data-account-launch]').click();assert page.evaluate('window.lastLaunch.account_id')==fixture.a['id'];assert 'SYNTHETIC-GMAIL-PASSWORD' not in page.content();steps.append('native bridge receives only owned account identifier')
            page.screenshot(path=str(output/'客户账号-桌面.png'),full_page=False)
            page.set_viewport_size({'width':390,'height':844});assert page.evaluate('document.documentElement.scrollWidth<=window.innerWidth+1');page.screenshot(path=str(output/'客户账号-手机.png'),full_page=False);steps.append('mobile account list fits viewport')
            fixture.action(fixture.customer,fixture.o,'request_refund',reason='界面测试撤销账号登录')
            page.reload();page.locator('.side-nav [data-view=my-accounts]').click();expect(page.locator('[data-account-launch]')).to_have_count(0);steps.append('refund removes launch entry')
            # Exercise the exact script shipped in Swift against synthetic login DOM, not a real platform.
            page=context.new_page()
            policy=(ROOT.parent/'澄路/Sources/Core/AccountLoginPolicy.swift').read_text().split('static let automation = #"""\n',1)[1].split('\n    """#',1)[0]
            def evaluate(code='',submit=False):return page.evaluate('(input)=>{return '+policy+'}',{'email':'owned@example.test','code':code,'submitEmail':submit})
            page.set_content('<form onsubmit="event.preventDefault();window.submitted=true"><input type=email><button type=submit>Continue</button></form>')
            assert evaluate()=='email';assert evaluate(submit=True)=='email_submitted';assert page.locator('input').input_value()=='owned@example.test'
            page.set_content('<form onsubmit="event.preventDefault()"><input autocomplete=one-time-code><button type=submit>Verify</button></form>')
            assert evaluate()=='otp';assert evaluate('123456')=='code_submitted';assert page.locator('input').input_value()=='123456'
            page.set_content('<div contenteditable=true role=textbox></div><div role=menu>other@example.test</div>');assert evaluate()=='identity_other'
            page.set_content('<div contenteditable=true role=textbox></div><div role=menu>owned@example.test</div>');assert evaluate()=='ready'
            page.set_content('<div contenteditable=true role=textbox>owned@example.test</div>');assert evaluate()=='identity_pending'
            page.set_content('<h1>Unable to verify your browser</h1>');assert evaluate()=='verification'
            steps.append('official-page fixtures: email submit, OTP submit, wrong identity rejected, identity required, challenge reported')
            browser.close()
    finally:fixture.doCleanups();CustomerLoginMail.tearDownClass()
    assert not errors,errors
    result={'passed':True,'external_services_called':False,'real_platform_login_verified':False,'steps':steps,'page_errors':errors};(output/'result.json').write_text(json.dumps(result,ensure_ascii=False,indent=2));print(json.dumps(result,ensure_ascii=False,indent=2))
if __name__=='__main__':run()
