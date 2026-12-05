"""Actual admin/customer UI over loopback. Temporary DB, no external requests."""
import json,select,subprocess,tempfile
from pathlib import Path
from urllib.parse import urlsplit
from playwright.sync_api import sync_playwright,expect

root=Path(__file__).resolve().parents[1]
out=root/'test-output/refund-ui';out.mkdir(parents=True,exist_ok=True)
with tempfile.TemporaryDirectory(prefix='chenglu-refund-ui-') as folder:
    with (out/'fixture-stderr.txt').open('wb') as err:
        proc=subprocess.Popen([str(root/'Resources/node'),str(Path(__file__).with_name('refund_browser_fixture.mjs')),folder],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=err)
        try:
            assert select.select([proc.stdout],[],[],10)[0],'Fixture not ready'
            fixture=json.loads(proc.stdout.readline());base='http://127.0.0.1:'+str(fixture['port'])
            with sync_playwright() as pw:
                browser=pw.chromium.launch(channel='msedge',headless=True);errors=[];outside=[]
                def page(email):
                    ctx=browser.new_context(service_workers='block',viewport={'width':1440,'height':1000})
                    def route(r):
                        if urlsplit(r.request.url).netloc==urlsplit(base).netloc:r.continue_()
                        else:outside.append(urlsplit(r.request.url).netloc);r.abort()
                    ctx.route('**/*',route);p=ctx.new_page();p.on('pageerror',lambda e:errors.append(str(e)));p.goto(base)
                    p.locator('[name=email]').fill(email);p.locator('[name=password]').fill('Refund-ui-fixture-password-54321');p.locator('#login-form [type=submit]').click();expect(p.locator('#login-form')).to_have_count(0)
                    return p
                admin=page('operator@example.test');customer=page('refund-customer@example.test')
                admin.locator('[data-action=navigate][data-id=admin]').click();admin.locator('[data-action=review-refund]').click()
                form=admin.locator('#modal-form');form.locator('[name=approve]').select_option('true');form.locator('[name=reason]').fill('UI fixture approval');form.locator('[type=submit]').click();expect(admin.locator('#dialog')).not_to_be_visible()
                expect(admin.locator('#content')).to_contain_text('等待线路撤权')
                customer.locator('aside [data-action=navigate][data-id=orders]').click();expect(customer.locator('#content')).to_contain_text('等待线路撤权');expect(customer.locator('tr').filter(has_text=fixture['orderId']).locator('[data-action=refund]')).to_have_count(0)
                customer.locator('[data-action=navigate][data-id=account]').click();expect(customer.locator('p.money').first).to_have_text('¥801.00')
                admin.locator('[data-action=refund-revocation]').click();dialog=admin.locator('#dialog');expect(dialog).to_contain_text('等待供应商侧撤权证明');dialog.screenshot(path=str(out/'waiting.png'))
                admin.locator('[data-action=refund-manual-proof]').click();form=admin.locator('#modal-form');expect(form.locator('[name=confirmTest]')).not_to_be_checked()
                form.locator('[name=evidence]').fill('TEST-SUPPLIER-001: 原凭据已在测试供应商侧作废，全部存量连接已关闭。');form.locator('[type=submit]').click();expect(form).to_be_visible()
                form.locator('[name=confirmTest]').check();form.locator('[type=submit]').click();expect(dialog).to_contain_text('已记录管理员人工证明');expect(dialog).to_contain_text('已完成测试退款');expect(dialog.locator('[data-action=refund-manual-proof]')).to_have_count(0);dialog.screenshot(path=str(out/'settled.png'))
                admin.locator('[data-action=refund-revocation]').last.click();expect(dialog).to_contain_text('已记录管理员人工证明')
                customer.locator('[data-action=refresh]').click();expect(customer.locator('p.money').first).to_have_text('¥1000.00');expect(customer.locator('#content')).to_contain_text('purchase-refund')
                assert not errors,errors;assert not outside,outside
                summary={'approvalDoesNotCreditBeforeRevocation':True,'customerCannotDuplicateRefund':True,'manualProofExplicitAndDistinguished':True,'proofConfirmationRequired':True,'settlementCreditsWalletOnce':True,'javascriptErrors':errors,'outsideOriginRequests':outside,'hostNetworkModified':False,'realMoney':False}
                (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n');print(json.dumps(summary,ensure_ascii=False));browser.close()
        finally:
            proc.stdin.close()
            try:proc.wait(timeout=5)
            except subprocess.TimeoutExpired:proc.terminate();proc.wait(timeout=5)
            proc.stdout.close()
