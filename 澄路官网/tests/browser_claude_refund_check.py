"""Actual customer/admin forms with disposable money and inventory; external traffic denied."""
import datetime,json,os,sys
from unittest.mock import patch
from pathlib import Path
from urllib.parse import urlsplit
sys.path.insert(0,str(Path(__file__).resolve().parent))
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from test_claude_refunds import ClaudeRefunds,app,base
from playwright.sync_api import sync_playwright,expect

ClaudeRefunds.setUpClass();case=ClaudeRefunds();case.setUp()
try:
 order,account,device,body=case.fixture()
 occurred=body['occurred_at']//60*60
 out=Path('test-output/claude-refund-ui');out.mkdir(parents=True,exist_ok=True)
 with sync_playwright() as pw:
  browser=pw.chromium.launch(channel='msedge',headless=True);external=[];errors=[]
  def page(role):
   context=browser.new_context(service_workers='block',viewport={'width':1440,'height':1100},timezone_id='UTC')
   def route(r):
    u=urlsplit(r.request.url)
    if u.scheme in ('http','https') and u.netloc==urlsplit(case.base).netloc:r.continue_()
    else:external.append(u.netloc);r.abort()
   context.route('**/*',route);p=context.new_page();p.on('pageerror',lambda e:errors.append(str(e)))
   if role=='customer':
    code,result=base.Client(case.base).call('/api/client/device/web-login',{'target':'orders'},{'Authorization':'Bearer '+device['deviceToken']});assert code==200,result
    ticket=result['data']['url'].split('#ticket=')[1]
    p.goto(case.base+'/client-login.html#ticket='+ticket);p.wait_for_url('**/account.html?**');p.wait_for_load_state('domcontentloaded')
    expect(p.locator('form[data-form=auth]')).to_have_count(0);assert '#ticket=' not in p.url
   else:
    p.goto(case.base+'/admin.html?view=orders&order='+order)
    f=p.locator('form[data-form=auth]');f.locator('[name=email]').fill(role+'@example.test');f.locator('[name=password]').fill('Test-'+role+'-93751');f.locator('[type=submit]').click()
    expect(p.locator('form[data-form=auth]')).to_have_count(0)
   p.goto(case.base+('/admin.html' if role=='admin' else '/account.html')+'?view=orders&order='+order)
   return p
  p=page('customer');p.locator('[data-claude-refund="'+order+'"]').click()
  f=p.locator('form[data-form=access-claude-refund-when]');f.locator('[name=occurred]').fill(datetime.datetime.utcfromtimestamp(occurred).strftime('%Y-%m-%dT%H:%M'));f.locator('[type=submit]').click()
  f=p.locator('form[data-form=access-claude-refund-choose]');expect(f).to_be_visible();f.locator('[name=account_id]').select_option(account);f.locator('[name=receipt_id]').select_option(body['receipt_id']);f.locator('[name=reason]').fill('Synthetic browser ban report');f.locator('[type=submit]').click()
  f=p.locator('form[data-form=access-claude-refund-confirm]');expect(f).to_be_visible();expect(f).to_contain_text('待核验申请');expect(f.locator('[name=confirmed]')).not_to_be_checked()
  f.screenshot(path=str(out/'customer-confirmation.png'))
  f.locator('[type=submit]').click();assert case.order(order)['claude_refund_claims']==[]
  f.locator('[name=confirmed]').check();f.locator('[type=submit]').click();expect(p.locator('#portal-modal')).not_to_be_visible()
  claim=case.order(order)['claude_refund_claims'][0];assert claim['occurred_at']==occurred and claim['state']=='requested'
  # Real supplier actions are represented by explicit test fixtures only.
  case.retire(order,account)
  admin=page('admin');admin.locator('[data-component-action="complete_component_refund"][data-refund-id="'+claim['component_refund_id']+'"]').click()
  f=admin.locator('form[data-form=access-lifecycle-order]');expect(f.locator('[name=amount]')).to_have_value(f"{claim['quoted_cents']/100:.2f}")
  assert f.locator('[name=amount]').get_attribute('readonly') is not None
  expect(f.locator('[name=coverage_verified]')).not_to_be_checked()
  f.locator('[name=review_note]').fill('Synthetic evidence reviewed; no actual upstream operation')
  f.locator('[name=reference]').fill('synthetic-browser-refund');f.locator('[name=confirmed]').check()
  f.locator('[type=submit]').click();assert case.order(order)['claude_refund_claims'][0]['state']=='requested'
  f.screenshot(path=str(out/'admin-review.png'));f.locator('[name=coverage_verified]').check();f.locator('[type=submit]').click();expect(admin.locator('#portal-modal')).not_to_be_visible()
  p.reload();expect(p.locator('.refund-claim')).to_contain_text('已完成退款')
  expect(p.locator('.refund-claim')).to_contain_text(f"已退 ¥{claim['quoted_cents']/100:.2f}")
  with app.connect() as c:
   money=c.execute("SELECT SUM(delta),COUNT(*) FROM wallet_ledger WHERE kind='component_refund' AND reference=?",(claim['component_refund_id'],)).fetchone()
   assert tuple(money)==(claim['quoted_cents'],1)
  # Exercise the existing whole-order admin form as well: it must use the locked
  # partial quote rather than the legacy full-order refund amount.
  with patch.dict(os.environ,{'CHENGLU_CLAUDE_REFUND_BASIS':'order'}):
   order,account,device,body=case.fixture();full=case.submit(order,body)
  case.retire(order,account);admin=page('admin')
  admin.locator('[data-order-action=refund]').click();f=admin.locator('form[data-form=order-action]')
  expect(f).to_contain_text('锁定金额：¥50.00');expect(f.locator('[name=coverage_verified]')).not_to_be_checked()
  f.locator('[name=review_note]').fill('Synthetic whole-package coverage review')
  if f.locator('[name=refund_reference]').count():f.locator('[name=refund_reference]').fill('whole-order-fixture')
  f.locator('[name=coverage_verified]').check();f.locator('[type=submit]').click();expect(admin.locator('#portal-modal')).not_to_be_visible()
  with app.connect() as c:
   money=c.execute("SELECT SUM(delta),COUNT(*) FROM wallet_ledger WHERE kind='order_refund' AND reference=?",(order,)).fetchone()
   assert tuple(money)==(5000,1)
  assert case.order(order)['status']=='refunded'
  assert not errors,errors;assert not external,external
  summary={'customerPreviewAndExplicitConsent':'passed','serverIncidentTimeQuote':'passed','adminMandatoryEvidenceReview':'passed','readOnlyRefundAmount':'passed','singleWalletCredit':'passed','customerCompletedState':'passed','wholeOrderFormUsesProratedAmount':'passed','javascriptErrors':errors,'externalRequests':external,'realMoneyMoved':False,'realSupplierActions':False}
  summary['devicePasswordlessCustomerEntry']='passed'
  (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n');print(json.dumps(summary,ensure_ascii=False));browser.close()
finally:case.tearDown();ClaudeRefunds.tearDownClass()
