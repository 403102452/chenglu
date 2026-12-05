"""From a device short ticket to renewal submission; no password entry or charge."""
import json,sys,uuid
from pathlib import Path
from urllib.parse import urlsplit
sys.path.insert(0,str(Path(__file__).resolve().parent))
from test_device_renewal_entry import DeviceRenewalEntry,app
from playwright.sync_api import sync_playwright,expect

DeviceRenewalEntry.setUpClass();case=DeviceRenewalEntry();case.setUp()
try:
 order,license,device=case.fixture();other,_,_=case.fixture()
 out=Path('test-output/device-renewal-ui');out.mkdir(parents=True,exist_ok=True)
 with sync_playwright() as pw:
  browser=pw.chromium.launch(headless=True,channel='msedge');errors=[];external=[]
  def page():
   context=browser.new_context(service_workers='block',viewport={'width':1440,'height':1000})
   def route(r):
    url=urlsplit(r.request.url)
    if url.scheme in ('http','https') and url.netloc==urlsplit(case.base).netloc:r.continue_()
    else:external.append(url.netloc);r.abort()
   context.route('**/*',route);p=context.new_page();p.on('pageerror',lambda e:errors.append(str(e)));return p
  p=page();token=case.ticket(device)
  p.goto(case.base+'/client-login.html#ticket='+token)
  f=p.locator('form[data-form=order-action][data-action=renew]');expect(f).to_be_visible()
  assert f.get_attribute('data-id')==order and order!=other
  assert '#ticket=' not in p.url and 'renew=1' not in p.url
  expect(p.locator('form[data-form=auth]')).to_have_count(0)
  with app.connect() as c:
   assert c.execute('SELECT COUNT(*) FROM orders WHERE renewal_of=?',(order,)).fetchone()[0]==0
   assert c.execute('SELECT COUNT(*) FROM wallet_ledger').fetchone()[0]==0
  f.screenshot(path=str(out/'renewal-confirmation.png'))
  # Cancel does not create an order. A fresh device ticket can open it again.
  p.locator('#portal-modal').evaluate('(dialog)=>dialog.close()');p.reload();expect(p.locator('#portal-modal')).not_to_be_visible()
  token=case.ticket(device);p.goto(case.base+'/client-login.html#ticket='+token);f=p.locator('form[data-form=order-action][data-action=renew]');expect(f).to_be_visible()
  f.locator('[name=notes]').fill('synthetic renewal from bound Mac');f.locator('[type=submit]').click();expect(p.locator('#portal-modal')).not_to_be_visible()
  with app.connect() as c:
   rows=c.execute('SELECT * FROM orders WHERE renewal_of=?',(order,)).fetchall();assert len(rows)==1 and rows[0]['status']=='pending_review'
   assert c.execute('SELECT COUNT(*) FROM orders WHERE renewal_of=?',(other,)).fetchone()[0]==0
   assert c.execute('SELECT COUNT(*) FROM wallet_ledger').fetchone()[0]==0
  # A component refund after ticket issuance is visible before presenting renewal.
  token=case.ticket(device)
  with app.connect() as c:c.execute("INSERT OR REPLACE INTO order_components(order_id,kind,amount_cents,state) VALUES(?,'membership',1,'refund_requested')",(order,))
  p.goto(case.base+'/client-login.html#ticket='+token);p.wait_for_url('**/account.html?**')
  expect(p.locator('body')).to_contain_text('暂不能从此入口续费')
  expect(p.locator('form[data-form=order-action][data-action=renew]')).to_have_count(0)
  # Revocation between native issue and browser consumption creates no web session.
  token=case.ticket(device)
  with app.connect() as c:c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(device['deviceId'],))
  denied=page();denied.goto(case.base+'/client-login.html#ticket='+token)
  expect(denied.locator('#status')).to_contain_text('设备授权发生变化')
  assert '#ticket=' not in denied.url
  assert denied.request.get(case.base+'/api/me').json()['user'] is None
  def fake_response(target):
   return lambda r:r.fulfill(status=200,content_type='application/json',body=json.dumps({'data':{'target':target}}))
  for target in ('https://example.invalid/account.html?view=orders&renew=1&order=CL1','//example.invalid/','/account.html?view=orders&renew=1&order=CL1&next=https://example.invalid/','/account.html?view=orders&renew=1&order=CL1#ticket=bad'):
   forged=page()
   forged.route('**/api/client/web-login/consume',fake_response(target))
   forged.goto(case.base+'/client-login.html#ticket=synthetic-invalid-destination')
   expect(forged.locator('#status')).to_contain_text('票据已结束')
   assert urlsplit(forged.url).path=='/client-login.html'
  assert not errors,errors;assert not external,external
  summary={'passwordlessDeviceRenewal':'passed','boundOrderSelection':'passed','cancelCreatesNoOrder':'passed','explicitSubmitCreatesOneUnpaidRenewal':'passed','refundStateBlocksLanding':'passed','revokedDeviceCreatesNoSession':'passed','invalidRedirectsRejected':4,'javascriptErrors':errors,'externalRequests':external,'realCharges':False}
  (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n');print(json.dumps(summary,ensure_ascii=False));browser.close()
finally:case.tearDown();DeviceRenewalEntry.tearDownClass()
