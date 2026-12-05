"""Real portal forms against disposable device ledger. No external connections."""
import datetime,json,sys
from pathlib import Path
from urllib.parse import urlsplit
sys.path.insert(0,str(Path(__file__).resolve().parent))
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from test_claude_coverage import ClaudeCoverage,app,base
from playwright.sync_api import sync_playwright,expect

ClaudeCoverage.setUpClass();case=ClaudeCoverage();case.setUp()
try:
 order,account,device,claim,body,record,_=case.enrolled()
 occurred=(case.now//60000+1)*60
 out=Path('test-output/coverage-ledger-ui');out.mkdir(parents=True,exist_ok=True)
 with sync_playwright() as pw:
  browser=pw.chromium.launch(channel='msedge',headless=True);errors=[];external=[]
  def new_page():
   context=browser.new_context(service_workers='block',viewport={'width':1440,'height':1100},timezone_id='UTC')
   def route(r):
    u=urlsplit(r.request.url)
    if u.scheme in ('http','https') and u.netloc==urlsplit(case.base).netloc:r.continue_()
    else:external.append(u.netloc);r.abort()
   context.route('**/*',route);p=context.new_page();p.on('pageerror',lambda e:errors.append(str(e)));return p
  p=new_page()
  code,result=base.Client(case.base).call('/api/client/device/web-login',{'target':'orders'},{'Authorization':'Bearer '+device['deviceToken']});assert code==200,result
  ticket=result['data']['url'].split('#ticket=')[1]
  p.goto(case.base+'/client-login.html#ticket='+ticket);p.wait_for_url('**/account.html?**')
  p.goto(case.base+'/account.html?view=orders&order='+order)
  history=p.locator('.coverage-history');expect(history).to_contain_text('保障登记记录（1）');history.locator('summary').click();expect(history).to_contain_text('设备上报、服务端留存')
  p.locator('[data-claude-refund="'+order+'"]').click()
  f=p.locator('form[data-form=access-claude-refund-when]');f.locator('[name=occurred]').fill(datetime.datetime.utcfromtimestamp(occurred).strftime('%Y-%m-%dT%H:%M'));f.locator('[type=submit]').click()
  f=p.locator('form[data-form=access-claude-refund-choose]');expect(f).to_be_visible()
  expect(f.locator('[name=account_id]')).to_have_count(0);expect(f.locator('[name=receipt_id]')).to_have_count(0)
  f.locator('[name=reason]').fill('Synthetic browser coverage claim')
  f.locator('[type=submit]').click();expect(f).to_be_visible();assert case.order(order)['claude_refund_claims']==[]
  f.locator('[name=coverage_window]').select_option('1');f.screenshot(path=str(out/'customer-window.png'));f.locator('[type=submit]').click()
  f=p.locator('form[data-form=access-claude-refund-confirm]');expect(f).to_be_visible();expect(f).to_contain_text('待核验申请');f.locator('[name=confirmed]').check();f.locator('[type=submit]').click();expect(p.locator('#portal-modal')).not_to_be_visible()
  saved=case.order(order)['claude_refund_claims'][0]
  assert saved['account_id']==account and saved['receipt_id']==claim['receipt_id'] and saved['coverage_id']==record['id']
  expect(p.locator('.refund-claim')).to_contain_text('关联保障登记');expect(p.locator('.refund-claim')).to_contain_text('仍须人工核验')
  case.retire(order,account)
  admin=new_page();admin.goto(case.base+'/admin.html?view=orders&order='+order)
  f=admin.locator('form[data-form=auth]');f.locator('[name=email]').fill('admin@example.test');f.locator('[name=password]').fill('Test-admin-93751');f.locator('[type=submit]').click();expect(admin.locator('form[data-form=auth]')).to_have_count(0)
  admin.goto(case.base+'/admin.html?view=orders&order='+order)
  admin.locator('[data-component-action="complete_component_refund"][data-refund-id="'+saved['component_refund_id']+'"]').click()
  f=admin.locator('form[data-form=access-lifecycle-order]');expect(f).to_contain_text('关联保障登记');expect(f.locator('[name=coverage_verified]')).not_to_be_checked()
  f.locator('[name=review_note]').fill('Synthetic evidence reviewed; no actual upstream action');f.locator('[name=reference]').fill('synthetic-coverage-refund');f.locator('[name=confirmed]').check()
  f.locator('[type=submit]').click();assert case.order(order)['claude_refund_claims'][0]['state']=='requested'
  f.screenshot(path=str(out/'admin-evidence.png'));f.locator('[name=coverage_verified]').check();f.locator('[type=submit]').click();expect(admin.locator('#portal-modal')).not_to_be_visible()
  p.reload();expect(p.locator('.refund-claim')).to_contain_text('已完成退款');expect(p.locator('.refund-claim')).to_contain_text('关联保障登记')
  with app.connect() as c:
   money=c.execute("SELECT SUM(delta),COUNT(*) FROM wallet_ledger WHERE kind='component_refund' AND reference=?",(saved['component_refund_id'],)).fetchone();assert tuple(money)==(saved['quoted_cents'],1)
  assert not errors,errors;assert not external,external
  summary={'coverageWindowSelection':'passed','noSilentAccountOrReceiptMismatch':'passed','immutableEvidenceVisibleToBothRoles':'passed','manualReviewStillMandatory':'passed','singleWalletCredit':'passed','javascriptErrors':errors,'externalRequests':external,'realMoneyMoved':False,'hostNetworkModified':False}
  (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n');print(json.dumps(summary,ensure_ascii=False));browser.close()
finally:case.doCleanups();ClaudeCoverage.tearDownClass()
