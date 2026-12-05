import sys,json,os
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from test_service_lifecycle import Lifecycle
from playwright.sync_api import sync_playwright
Lifecycle.setUpClass();case=Lifecycle('test_allocation_locked_after_payment_and_requires_correct_sum_owner_csrf');case.setUp()
try:
 ident=case.new();case.action(ident,'quote',True,amount_cents=10000,plan='UI isolated terms',payment_info='fixture only')
 with sync_playwright() as p:
  browser=p.chromium.launch(headless=True,channel="msedge")
  errors=[]
  admin=browser.new_page(viewport={'width':1440,'height':1000});admin.on('pageerror',lambda e:errors.append(str(e)))
  def login(page,role):
   page.goto(case.base+('/admin.html' if role=='admin' else '/account.html'))
   page.locator('form[data-form="auth"] [name="email"]').fill(role+'@example.test')
   page.locator('form[data-form="auth"] [name="password"]').fill('Test-'+role+'-93751')
   page.locator('form[data-form="auth"] button[type="submit"]').click()
   page.locator('[data-action="logout"]').wait_for()
  def openorder(page):
   page.locator('[data-view="orders"]').first.click()
   page.locator('[data-order="'+ident+'"]').first.click()
  login(admin,'admin');openorder(admin)
  admin.locator('[data-component-action="allocate_components"]').click()
  form=admin.locator('form[data-form="access-lifecycle-order"]')
  for field,value in [('software','30'),('network','20'),('membership','50')]:form.locator('[name="'+field+'"]').fill(value)
  form.locator('[name="confirmed"]').check();form.locator('button[type="submit"]').click();admin.locator('#portal-modal').wait_for(state='hidden')
  assert len(case.order(ident)['components'])==3
  assert case.action(ident,'accept_quote')[0]==200
  case.pay(ident);license=case.license(ident)
  customer=browser.new_page(viewport={'width':1100,'height':1000});customer.on('pageerror',lambda e:errors.append(str(e)))
  login(customer,'customer');openorder(customer)
  customer.locator('[data-component-action="component_refund"][data-kind="membership"]').click()
  customer.locator('form[data-form="access-lifecycle-order"] [name="reason"]').fill('isolated UI refund test')
  customer.locator('form[data-form="access-lifecycle-order"] button[type="submit"]').click();customer.locator('#portal-modal').wait_for(state='hidden')
  admin.reload();openorder(admin);admin.locator('[data-component-action="complete_component_refund"]').click()
  form=admin.locator('form[data-form="access-lifecycle-order"]');form.locator('[name="amount"]').fill('50');form.locator('[name="reference"]').fill('UI-FIXTURE-REFUND');form.locator('[name="confirmed"]').check();form.locator('button[type="submit"]').click();admin.locator('#portal-modal').wait_for(state='hidden')
  assert case.order(ident)['component_refunds'][0]['state']=='completed'
  assert case.exits(license,ip='8.8.4.4')[0]==200
  assert case.action(ident,'component_refund',kind='network',reason='UI task test')[0]==200
  admin.reload();openorder(admin);admin.locator('[data-upstream-order]').click();admin.locator('[data-upstream-task]').first.click()
  form=admin.locator('form[data-form="access-lifecycle-task"]');form.locator('[name="note"]').fill('isolated started');form.locator('button[type="submit"]').click();admin.locator('#portal-modal').wait_for(state='hidden')
  admin.locator('[data-upstream-order]').click();admin.locator('[data-upstream-task]').first.click()
  form=admin.locator('form[data-form="access-lifecycle-task"]');form.locator('[name="state"]').select_option('completed');form.locator('[name="note"]').fill('isolated result');form.locator('[name="receipt"]').fill('SUPPLIER-FIXTURE-ONLY');form.locator('[name="confirmed"]').check();form.locator('button[type="submit"]').click();admin.locator('#portal-modal').wait_for(state='hidden')
  admin.wait_for_timeout(500)
  admin.locator('section.panel').filter(has=admin.get_by_role('heading',name='分项权益与退款')).screenshot(path=os.environ.get('CHENGLU_UI_SCREENSHOT','/private/tmp/chenglu-lifecycle-ui.png'))
  assert not errors,errors
  print(json.dumps({'allocation_ui':'passed','customer_refund_ui':'passed','admin_refund_ui':'passed','upstream_receipt_ui':'passed','javascript_errors':errors,'environment':'isolated local fixtures; no actual payments or upstream actions'},ensure_ascii=False))
  browser.close()
finally:case.tearDown();Lifecycle.tearDownClass()
