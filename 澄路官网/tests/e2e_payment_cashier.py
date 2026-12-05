"""Local-only cashier acceptance with a fake provider; never calls a payment service."""
import json,sys,tempfile,time
from pathlib import Path
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[1];sys.path[:0]=[str(ROOT),str(ROOT/'tests')]
from playwright.sync_api import sync_playwright,expect
from test_payment_cashier import PaymentCashier
import test_workflow as base
import payments,integration_config

class Fake:
    s={'seller_id':'ISOLATED-TEST'}
    paid=False
    queries=0
    def create(self,row):return 'https://qr.alipay.com/ISOLATED-NOT-A-PAYMENT'
    def query(self,row):
        self.queries+=1
        return {'id':row['id'],'reference':'TEST-'+row['id'],'amount_cents':row['amount_cents'],'paid':self.paid}

def run():
    PaymentCashier.setUpClass();fake=Fake();errors=[];external=[]
    output=ROOT/'test-output'/'payment-cashier';output.mkdir(parents=True,exist_ok=True)
    try:
        ready={name:{'enabled':name=='alipay','configured':name=='alipay','missing':[]} for name in ('wechat','alipay','mail')}
        with patch.object(payments,'provider',return_value=fake),patch.object(integration_config,'readiness',return_value=ready),patch.object(integration_config,'load',return_value={}),sync_playwright() as pw:
            browser=pw.chromium.launch(executable_path='/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',headless=True)
            try:
                context=browser.new_context(viewport={'width':390,'height':844},is_mobile=True,has_touch=True)
                def route(r):
                    if r.request.url.startswith(PaymentCashier.base+'/'):r.continue_()
                    else:external.append(r.request.url);r.abort()
                context.route('**/*',route)
                page=context.new_page();page.on('pageerror',lambda e:errors.append(str(e)))
                page.goto(PaymentCashier.base+'/account.html?view=wallet')
                page.locator('[name=email]').fill('customer@example.test');page.locator('[name=password]').fill('Test-customer-93751')
                page.locator('form[data-form=auth] [type=submit]').click()
                page.locator('[data-payment-create=alipay]').click()
                page.locator('form[data-form=integration-payment] [name=amount]').fill('50')
                page.locator('form[data-form=integration-payment] [type=submit]').click()
                expect(page.locator('[data-payment-qr]')).to_be_visible()
                page.wait_for_function("document.querySelector('[data-payment-qr]')?.naturalWidth > 0")
                expect(page.locator('[data-payment-countdown]')).to_contain_text('二维码有效期')
                ident=page.locator('[data-payment-cashier]').get_attribute('data-payment-cashier')
                assert page.evaluate('document.documentElement.scrollWidth<=innerWidth')
                page.locator('#portal-modal').screenshot(path=str(output/'支付宝充值-手机.png'))
                fake.paid=True
                expect(page.locator('[data-payment-cashier]')).to_contain_text('款项已确认并计入站内余额',timeout=15000)
                expect(page.locator('[data-payment-qr]')).to_have_count(0)
                assert PaymentCashier.customer.call('/api/ops/wallet')[1]['balance_cents']==5000
                page.screenshot(path=str(output/'充值到账-手机.png'),full_page=True)
                page.locator('#close-modal').click();fake.paid=False
                page.locator('[data-payment-create=alipay]').click()
                page.locator('form[data-form=integration-payment] [name=amount]').fill('10')
                page.locator('form[data-form=integration-payment] [type=submit]').click()
                expect(page.locator('[data-payment-qr]')).to_be_visible()
                page.wait_for_function("document.querySelector('[data-payment-qr]')?.naturalWidth > 0")
                second=page.locator('[data-payment-cashier]').get_attribute('data-payment-cashier')
                page.locator('#close-modal').click();before=fake.queries
                page.wait_for_timeout(5500);assert fake.queries==before,'Closed cashier must stop polling'
                with base.app.connect() as c:c.execute('UPDATE payment_intents SET created_at=? WHERE id=?',(int(time.time())-901,second))
                page.reload();page.locator('[data-payment="'+second+'"]').click()
                expect(page.locator('[data-payment-qr]')).to_be_hidden()
                expect(page.locator('[data-payment-countdown]')).to_contain_text('展示已到期')
                page.locator('[data-payment-check]').click()
                expect(page.locator('[data-payment-feedback]')).to_contain_text('自动查询已暂停')
                # Late confirmed payment is still credited exactly once.
                fake.paid=True;page.locator('[data-payment-check]').click()
                expect(page.locator('[data-payment-cashier]')).to_contain_text('款项已确认并计入站内余额')
                assert PaymentCashier.customer.call('/api/ops/wallet')[1]['balance_cents']==6000
                assert not errors,errors;assert not external,external
                print(json.dumps({'passed':True,'checks':['mobile cashier','automatic credit','stop on close','expired QR hidden','late payment credited'],'external_requests':len(external),'page_errors':errors},ensure_ascii=False))
            finally:browser.close()
    finally:PaymentCashier.tearDownClass()

if __name__=='__main__':run()
