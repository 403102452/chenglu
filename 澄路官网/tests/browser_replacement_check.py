"""Admin replacement form against disposable local server; external requests denied."""
import json,sys
from pathlib import Path
from urllib.parse import urlsplit
sys.path.insert(0,str(Path(__file__).resolve().parent))
from test_account_replacement import Replacement
from playwright.sync_api import sync_playwright,expect

Replacement.setUpClass();case=Replacement();case.setUp()
try:
 device,old,new,license,order,body=case.fixture()
 out=Path('test-output/account-replacement-ui');out.mkdir(parents=True,exist_ok=True)
 with sync_playwright() as pw:
  browser=pw.chromium.launch(headless=True,channel='msedge')
  context=browser.new_context(viewport={'width':1440,'height':1000},service_workers='block')
  external=[];errors=[];submitted=[]
  def route(r):
   u=urlsplit(r.request.url)
   if u.scheme in ('http','https') and u.netloc==urlsplit(case.base).netloc:r.continue_()
   else:external.append(u.netloc);r.abort()
  context.route('**/*',route)
  page=context.new_page();page.on('pageerror',lambda e:errors.append(str(e)))
  page.on('request',lambda r:submitted.append(r.post_data_json) if r.url.endswith('/api/admin/ops/account/replace') else None)
  page.goto(case.base+'/admin.html');f=page.locator('form[data-form=auth]')
  f.locator('[name=email]').fill('admin@example.test');f.locator('[name=password]').fill('Test-admin-93751');f.locator('[type=submit]').click()
  page.locator('.side-nav [data-view=supply]').click();page.locator('[data-ops=replace][data-id="'+old+'"]').click()
  f=page.locator('form[data-form=ops-replace]');expect(f).to_contain_text('剩余有效期保持')
  f.locator('[name=new_account]').select_option(new+':1');f.locator('[name=evidence]').fill('synthetic browser recovery receipt')
  expect(f.locator('[name=upstream_revoked]')).not_to_be_checked()
  f.screenshot(path=str(out/'replacement-confirmation.png'))
  f.locator('[type=submit]').click();assert submitted==[], 'unchecked confirmation submitted a request'
  f.locator('[name=upstream_revoked]').check();f.locator('[type=submit]').click()
  expect(page.locator('#portal-modal')).not_to_be_visible()
  expect(page.locator('#workspace')).to_contain_text('已换号，旧记录保留')
  assert len(submitted)==1 and submitted[0]['upstream_revoked'] is True
  assert case.row(old)['status']=='revoked' and case.row(new)['status']=='assigned'
  assert case.row(old)['order_id']==case.row(new)['order_id']==order
  expect(page.locator('body')).not_to_contain_text('TEST-DELIVERY-SESSION')
  code,result=case.call_device(device,'ai-accounts');assert code==200
  assert {a['id']:a['state'] for a in result['data']['accounts']}=={old:'revoked',new:'assigned'}
  page.locator('#workspace').screenshot(path=str(out/'replacement-complete.png'))
  assert not errors,errors;assert not external,external
  browser.close()
  summary={'adminForm':'passed','explicitUpstreamConfirmation':'passed','singleSubmission':'passed','nativeDeviceCardStates':'passed','credentialPrivacy':'passed','javascriptErrors':errors,'externalRequests':external,'realUpstreamActions':False}
  (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n');print(json.dumps(summary,ensure_ascii=False))
finally:case.tearDown();Replacement.tearDownClass()
