"""Browser form + real local ingress, all outside-origin requests denied."""
import json,sys
from pathlib import Path
from urllib.parse import urlsplit
sys.path.insert(0,str(Path(__file__).resolve().parent));sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from test_ingress_authority import WebsiteIngress,app
from playwright.sync_api import sync_playwright,expect
WebsiteIngress.setUpClass();case=WebsiteIngress();case.setUp()
try:
 order=case.new();out=Path('test-output/ingress-ui');out.mkdir(parents=True,exist_ok=True)
 with sync_playwright() as pw:
  browser=pw.chromium.launch(channel='msedge',headless=True);errors=[];external=[]
  def page(role):
   ctx=browser.new_context(service_workers='block',viewport={'width':1440,'height':1000})
   def route(r):
    url=urlsplit(r.request.url)
    if url.scheme in ('http','https') and url.netloc==urlsplit(case.base).netloc:r.continue_()
    else:external.append(url.netloc);r.abort()
   ctx.route('**/*',route);p=ctx.new_page();p.on('pageerror',lambda e:errors.append(str(e)))
   p.goto(case.base+('/admin.html' if role=='admin' else '/account.html')+'?view=orders&order='+order)
   f=p.locator('form[data-form=auth]');f.locator('[name=email]').fill(role+'@example.test');f.locator('[name=password]').fill('Test-'+role+'-93751');f.locator('[type=submit]').click();expect(f).to_have_count(0)
   return p
  admin=page('admin');admin.locator('[data-ingress-action=terms]').click()
  f=admin.locator('form[data-form=access-ingress]');expect(f).to_be_visible();expect(f.locator('[name=confirmed]')).not_to_be_checked()
  # Optional numeric limits really accept blank; byte counts exceed money-field limits.
  f.locator('[name=monthlyBytes]').fill('100000000');f.locator('[name=connections]').fill('2')
  f.locator('[name=overage]').select_option('suspend');f.locator('[name=existingConnections]').select_option('disconnect')
  f.locator('[name=video]').select_option('unspecified');f.locator('[name=downloads]').select_option('allowed')
  f.locator('[type=submit]').click();assert case.order(order)['network_terms'] is None
  f.locator('[name=confirmed]').check();f.locator('[type=submit]').click();expect(admin.locator('#portal-modal')).not_to_be_visible()
  terms=case.order(order)['network_terms'];assert terms['monthlyBytes']==100000000 and terms['rateMbps'] is None and terms['graceSeconds'] is None
  assert case.order(order)['status']=='quoted'
  customer=page('customer');section=customer.locator('section.panel').filter(has=customer.get_by_role('heading',name='自营网络权益',exact=True))
  expect(section).to_contain_text('100000000 字节');expect(section).to_contain_text('不限 / 2 个');section.screenshot(path=str(out/'customer-terms.png'))
  assert case.action(order,'accept_quote')[0]==200;case.pay(order);license=case.license(order);device=case.device(license)
  admin.reload();admin.locator('[data-ingress-action=provision]').click();f=admin.locator('form[data-form=access-ingress]')
  f.locator('[name=name]').fill('浏览器联调出口');f.locator('[name=confirmed]').check();f.locator('[type=submit]').click();expect(admin.locator('#portal-modal')).not_to_be_visible()
  job=case.order(order)['network_ingress'][0];assert job['state']=='pending';assert case.config(device)['exits']==[]
  case.worker.sync(job['id']);admin.locator('[data-ingress-action=refresh]').click()
  section=admin.locator('section.panel').filter(has=admin.get_by_role('heading',name='自营网络权益',exact=True))
  expect(section).to_contain_text('已收到有效回执');p=case.config(device)['exits'][0]['provider']['proxies'][0];s,response=case.tunnel(p);assert b'200' in response;case.echo(s,b'ui-fixture')
  case.worker.sync(job['id']);admin.locator('[data-ingress-action=refresh]').click();expect(section).to_contain_text('上传 10 字节');admin.screenshot(path=str(out/'actual-receipt.png'),full_page=True)
  admin.locator('[data-ingress-action=cancel]').click();f=admin.locator('form[data-form=access-ingress]');expect(f.locator('[name=confirmed]')).not_to_be_checked()
  f.locator('[type=submit]').click();assert case.job(job)['desiredActive']
  f.locator('[name=confirmed]').check();f.locator('[type=submit]').click();expect(admin.locator('#portal-modal')).not_to_be_visible()
  case.settled(job);assert s.recv(1)==b'';assert b'407' in case.tunnel(p)[1]
  customer.reload();section=customer.locator('section.panel').filter(has=customer.get_by_role('heading',name='自营网络权益',exact=True));expect(section).to_contain_text('已确认停止');section.screenshot(path=str(out/'customer-stopped.png'))
  # A distinct notify-only order produces a durable, customer-visible alert without cutting traffic.
  quota_order,_,_,qj,qp=case.provision(dict(__import__('test_ingress_authority').POLICY,monthlyBytes=8,overage='notify'))
  qs,qr=case.tunnel(qp);assert b'200' in qr;case.echo(qs,b'abcd');case.worker.sync(qj['id'])
  customer.goto(case.base+'/account.html?view=orders&order='+quota_order)
  quota_section=customer.locator('section.panel').filter(has=customer.get_by_role('heading',name='自营网络权益',exact=True))
  expect(quota_section).to_contain_text('额度提醒：');expect(quota_section).to_contain_text('按套餐继续接入');expect(quota_section).to_contain_text('已收到有效回执')
  expect(quota_section.locator('p').filter(has_text='额度提醒：')).to_have_count(1)
  case.echo(qs,b'more');case.worker.sync(qj['id']);customer.reload()
  expect(quota_section.locator('p').filter(has_text='额度提醒：')).to_have_count(1)
  quota_section.screenshot(path=str(out/'customer-quota-notice.png'))
  assert not errors,errors;assert not external,external
  summary={'prepaymentTermsForm':'passed','explicitConfirmation':'passed','optionalUnlimitedFields':'passed','customerTermsDisplay':'passed','queuedProvision':'passed','actualTCPMeterReceipt':'passed','oneUserDisableAndConnectionClose':'passed','customerStoppedState':'passed','quotaNoticeVisibleAfterReload':'passed','notifyTrafficContinues':'passed','quotaNoticeNotDuplicated':'passed','javascriptErrors':errors,'outsideOriginRequests':external,'realMoneyOrPublicNetwork':False}
  (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n');print(json.dumps(summary,ensure_ascii=False));browser.close()
finally:case.doCleanups();WebsiteIngress.tearDownClass()
