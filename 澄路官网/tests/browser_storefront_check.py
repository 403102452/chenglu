"""Isolated two-session browser acceptance. No real orders, emails or payments."""
import json,os,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from test_storefront_admin import StorefrontAdmin
from playwright.sync_api import sync_playwright,expect
StorefrontAdmin.setUpClass();case=StorefrontAdmin();case.setUp();root=Path(os.environ.get('CHENGLU_UI_OUTPUT','/private/tmp/chenglu-front-ui'));root.mkdir(parents=True,exist_ok=True)
try:
 with sync_playwright() as p:
  browser=p.chromium.launch(headless=True,channel='msedge');errors=[]
  admin=browser.new_context(viewport={'width':1440,'height':1050}).new_page();client=browser.new_context(viewport={'width':1360,'height':1000}).new_page()
  for page in (admin,client):page.on('pageerror',lambda e:errors.append(str(e)))
  def login(page,role):
   page.goto(case.base+('/admin.html' if role=='admin' else '/account.html'))
   page.locator('form[data-form="auth"] [name=email]').fill(role+'@example.test');page.locator('form[data-form="auth"] [name=password]').fill('Test-'+role+'-93751');page.locator('form[data-form="auth"] [type=submit]').click();page.locator('[data-action=logout]').wait_for()
  def save(form,page):
   form.locator('[type=submit]').click();page.locator('#portal-modal').wait_for(state='hidden');page.wait_for_timeout(400)
  login(admin,'admin');login(client,'customer');client.goto(case.base+'/#/shop');client.locator('[data-buy="software-lifetime"]').first.wait_for()
  admin.locator('[data-view=products]').click();admin.locator('[data-storefront-group=software]').click();form=admin.locator('form[data-form="access-storefront-catalog"]');form.locator('[name=name]').fill('前后台联动测试软件');form.locator('[name=description]').fill('商家后台编辑的介绍');form.locator('[name=price_0]').fill('398.50');save(form,admin)
  expect(client.locator('#price-cards')).to_contain_text('前后台联动测试软件',timeout=12000);expect(client.locator('#price-cards')).to_contain_text('398.5')
  admin.locator('[data-view=orders]').click()
  client.locator('[data-buy="software-lifetime"]').first.click();form=client.locator('#checkout-form');form.locator('[name=notes]').fill('前台下单同步后台的测试备注');form.locator('[name=accepted]').check();form.locator('[type=submit]').click();client.wait_for_url('**/account.html?order=*');order=client.url.split('order=')[1]
  expect(admin.locator('[data-order="'+order+'"]')).to_be_visible(timeout=12000);admin.locator('[data-order="'+order+'"]').click();expect(admin.locator('#workspace')).to_contain_text('前台下单同步后台的测试备注')
  admin.locator('[data-order-action=quote]').click();form=admin.locator('form[data-form=order-action]');form.locator('[name=amount]').fill('398.50');form.locator('[name=plan]').fill('后台确认的测试方案');form.locator('[name=payment_info]').fill('测试收款说明，不进行真实付款');save(form,admin)
  expect(client.locator('#workspace')).to_contain_text('后台确认的测试方案',timeout=12000);expect(client.locator('[data-order-action=accept_quote]')).to_be_visible()
  client.locator('[data-order-action=accept_quote]').click();save(client.locator('form[data-form=order-action]'),client)
  expect(admin.locator('#workspace .od-state')).to_contain_text('待付款',timeout=12000)
  client.locator('[data-order-action=payment_report]').click();f=client.locator('form[data-form=order-action]');f.locator('[name=payment_reference]').fill('仅测试付款登记');save(f,client)
  expect(admin.locator('#workspace')).to_contain_text('仅测试付款登记',timeout=12000);expect(admin.locator('#workspace .od-state')).to_contain_text('收款核实中')
  admin.screenshot(path=str(root/'后台收到前台订单.png'),full_page=True)
  # Opening a modal and typing must survive a concurrent customer action.
  admin.locator('[data-view=settings]').click();admin.locator('[data-storefront-content]').click();f=admin.locator('form[data-form="access-storefront-content"]');f.locator('[name=heroTitle]').fill('后台配置同步首页');f.locator('[name=noticeTitle]').fill('测试公告');f.locator('[name=noticeBody]').fill('这是后台发布的公告');f.locator('[name=noticeEnabled]').check()
  case.customer.call('/api/tickets',{'subject':'并发更新','body':'编辑时出现新工单'})
  admin.wait_for_timeout(5500);expect(f.locator('[name=heroTitle]')).to_have_value('后台配置同步首页');save(f,admin)
  client.goto(case.base+'/#/');expect(client.locator('h1').first).to_contain_text('后台配置同步首页');expect(client.locator('.notice-current').first).to_contain_text('这是后台发布的公告')
  # Front page manual support form creates a real backend ticket with owner scope.
  admin.locator('[data-view=tickets]').click();client.locator('[data-cs-toggle]').click();client.locator('[data-cs-human]').click();support=client.locator('[data-support-request]');support.locator('[name=order_id]').fill(order);support.locator('[name=subject]').fill('前台直接提交的人工工单');support.locator('[name=body]').fill('请后台检查这个测试订单');support.locator('[type=submit]').click();expect(support.locator('[data-support-result]')).to_contain_text('已进入后台')
  expect(admin.locator('#workspace')).to_contain_text('前台直接提交的人工工单',timeout=12000)
  row=admin.locator('tr').filter(has_text='前台直接提交的人工工单');row.locator('[data-ticket]').click();f=admin.locator('form[data-form=ticket-reply]');f.locator('[name=body]').fill('后台回复已同步');f.locator('[type=submit]').click()
  client.goto(case.base+'/account.html?view=tickets');row=client.locator('tr').filter(has_text='前台直接提交的人工工单');row.locator('[data-ticket]').click();expect(client.locator('#workspace')).to_contain_text('后台回复已同步')
  # FAQ configuration and small-screen rendering, including reduced motion.
  admin.locator('[data-view=settings]').click();admin.locator('[data-storefront-faq]').click();f=admin.locator('form[data-form="access-storefront-faq"]');f.locator('[name=faq_question]').first.fill('后台可以配置问答吗？');f.locator('[name=faq_answer]').first.fill('可以，保存后前台会同步。');save(f,admin)
  client.set_viewport_size({'width':375,'height':812});client.emulate_media(reduced_motion='reduce');client.goto(case.base+'/#/help');expect(client.locator('summary').filter(has_text='后台可以配置问答吗？')).to_be_visible();client.screenshot(path=str(root/'手机端配置后的问答.png'),full_page=True)
  assert client.evaluate('document.documentElement.scrollWidth<=innerWidth'), 'mobile horizontal overflow'
  assert client.locator('.site-header .nav-links').is_hidden()
  assert client.locator('.nav-auth .button').first.bounding_box()['height']<=60
  client.locator('[data-cs-toggle]').click();client.locator('[data-cs-human]').click();client.locator('[data-support-request] [name=subject]').fill('手机端可编辑');client.locator('[data-support-request] [name=body]').fill('测试表单可滚动');client.locator('[data-support-request] [type=submit]').scroll_into_view_if_needed();expect(client.locator('[data-support-request] [type=submit]')).to_be_in_viewport();client.locator('[data-cs-close]').click()
  client.set_viewport_size({'width':812,'height':375});client.reload();expect(client.locator('summary').filter(has_text='后台可以配置问答吗？')).to_be_visible();assert client.evaluate('document.documentElement.scrollWidth<=innerWidth')
  assert not errors,errors
  print(json.dumps({'catalog_publish_and_price':'passed','customer_order_to_admin_without_reload':'passed','admin_quote_to_customer_without_reload':'passed','customer_payment_report_to_admin':'passed','editing_survives_sync':'passed','notice_and_faq_publish':'passed','support_form_to_backend_and_reply':'passed','mobile_375_and_landscape':'passed','javascript_errors':errors,'scope':'local isolated fixtures; no actual payment or deployment'},ensure_ascii=False))
  browser.close()
finally:StorefrontAdmin.tearDownClass()
