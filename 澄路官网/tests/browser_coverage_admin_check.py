"""Exercise actual admin controls and device ledger with disposable data only."""
import json,sys,time,uuid
from pathlib import Path
from urllib.parse import urlsplit
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parent))
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from test_claude_coverage import ClaudeCoverage,app,base
from playwright.sync_api import sync_playwright,expect

ClaudeCoverage.setUpClass();case=ClaudeCoverage();case.setUp()
try:
 out=Path('test-output/coverage-admin-ui');out.mkdir(parents=True,exist_ok=True)
 def configuration():return case.admin.call('/api/admin/claude-coverage/policy')[1]
 original=configuration()
 with sync_playwright() as pw:
  browser=pw.chromium.launch(channel='msedge',headless=True);errors=[];external=[]
  def page():
   ctx=browser.new_context(service_workers='block',viewport={'width':1320,'height':1000})
   def route(r):
    u=urlsplit(r.request.url)
    if u.scheme in ('http','https') and u.netloc==urlsplit(case.base).netloc:r.continue_()
    else:external.append(u.netloc);r.abort()
   ctx.route('**/*',route);p=ctx.new_page();p.on('pageerror',lambda e:errors.append(str(e)))
   p.goto(case.base+'/admin.html');f=p.locator('form[data-form=auth]');f.locator('[name=email]').fill('admin@example.test');f.locator('[name=password]').fill('Test-admin-93751');f.locator('[type=submit]').click()
   expect(p.locator('form[data-form=auth]')).to_have_count(0)
   p.locator('[data-view=settings]').click();return p
  def open_admin(p):p.locator('[data-coverage-admin=open]').first.click();expect(p.locator('.coverage-admin')).to_be_visible()
  def edit(p,sample,lease,terms):
   p.locator('[data-coverage-admin=edit]').click();f=p.locator('form[data-form=access-coverage-edit]')
   f.locator('[name=sampleSeconds]').fill(str(sample));f.locator('[name=leaseSeconds]').fill(str(lease));f.locator('[name=terms]').fill(terms);return f
  def confirm(p):
   f=p.locator('form[data-form=access-coverage-confirm]');f.locator('[name=confirmed]').check();f.locator('[type=submit]').click();return f
  p=page()
  with patch.dict('os.environ',{'CHENGLU_CLAUDE_REFUND_BASIS':''}):
   open_admin(p);expect(p.locator('[data-coverage-admin=edit]')).to_be_disabled();expect(p.locator('.coverage-admin')).to_contain_text('未配置，不能启用保障')
   p.locator('#close-modal').click()
  assert configuration()==original
  open_admin(p);p.locator('[data-coverage-admin=edit]').click();f=p.locator('form[data-form=access-coverage-edit]')
  expect(f.locator('[name=sampleSeconds]')).to_have_value('');expect(f.locator('[name=leaseSeconds]')).to_have_value('');expect(f.locator('[name=terms]')).to_have_value('')
  f.locator('[name=terms]').fill('Abandoned draft');p.keyboard.press('Escape');expect(p.locator('#portal-modal')).not_to_be_visible();assert configuration()==original
  open_admin(p);p.locator('[data-coverage-admin=edit]').click();f=p.locator('form[data-form=access-coverage-edit]');expect(f.locator('[name=terms]')).to_have_value('')
  sample_terms='Synthetic terms <img src=x onerror="window.coverageXSS=1">\nManual review; no automatic guarantee.'
  f.locator('[name=sampleSeconds]').fill('20');f.locator('[name=leaseSeconds]').fill('20');f.locator('[name=terms]').fill(sample_terms);f.locator('[type=submit]').click()
  expect(f.locator('[role=alert]')).to_contain_text('登记窗口必须大于采样间隔');assert configuration()==original
  f.locator('[name=leaseSeconds]').fill('60');f.locator('[type=submit]').click()
  f=p.locator('form[data-form=access-coverage-confirm]');expect(f.locator('[name=confirmed]')).not_to_be_checked();expect(f).to_contain_text('客户端需重新读取并明确接受新版本')
  f.locator('[type=submit]').click();assert configuration()==original
  confirm(p);expect(p.locator('.coverage-admin')).to_contain_text('已启用');first=configuration();assert first['revision']==original['revision']+1
  expect(p.locator('.coverage-admin img')).to_have_count(0);assert p.evaluate('window.coverageXSS||0')==0
  p.locator('#portal-modal').screenshot(path=str(out/'enabled-desktop.png'))
  # Use actual device enrollment to verify changes affect the signed client protocol.
  order,account,device,claim=case.fixture();case.now=int(time.time()*1000)
  body={'requestId':str(uuid.uuid4()),'policyId':first['policy']['id'],'accepted':True,'orderId':order,'accountId':account,'receiptId':claim['receipt_id'],
        'observation':{'phase':'protected','generation':str(uuid.uuid4()),'exitIPv4':'1.1.1.1','sourceDigest':'a'*64,'observedAt':case.now,'conflictFree':True,'claudeReachable':True}}
  code,r=case.call(device,'enroll',body);assert code==200,r;record=case.decoded(r)['coverage']
  stale=page();open_admin(stale);f=edit(stale,25,75,'Stale admin draft');f.locator('[type=submit]').click()
  f=edit(p,30,90,'Replacement synthetic terms');f.locator('[type=submit]').click();confirm(p);expect(p.locator('.coverage-admin')).to_contain_text('每 30 秒采样')
  second=configuration();assert second['revision']==first['revision']+1
  stale_form=confirm(stale);expect(stale_form.locator('[role=alert]')).to_contain_text('版本已变化');assert configuration()==second
  code,r=case.call(device,'status',{'nonce':str(uuid.uuid4())},at=case.now+20000);assert code==200,r;assert case.decoded(r)['configuration']==second
  pulse=case.pulse(body,record,case.now+20000);code,r=case.call(device,'pulse',pulse,at=case.now+20000);assert code==200,r
  stopped=case.decoded(r)['coverage'];assert stopped['reason']=='policy-changed' and stopped['recordedUntil']==record['recordedUntil'] and stopped['policy']==first['policy']
  p.locator('[data-coverage-admin=disable]').click();f=p.locator('form[data-form=access-coverage-confirm]');expect(f.locator('[name=confirmed]')).not_to_be_checked()
  f.locator('[type=submit]').click();assert configuration()==second
  confirm(p);expect(p.locator('.coverage-admin')).to_contain_text('未启用');disabled=configuration();assert disabled['revision']==second['revision']+1 and not disabled['enabled']
  history=case.admin.call('/api/admin/claude-coverage')[1]['history'];assert [h['enabled'] for h in history[:3]]==[False,True,True];assert history[2]['policy']==first['policy']
  p.set_viewport_size({'width':390,'height':844});p.locator('.coverage-admin details').nth(2).locator('summary').click()
  expect(p.locator('.coverage-admin')).to_contain_text(sample_terms)
  assert p.locator('#portal-modal').evaluate('(el)=>el.scrollWidth<=el.clientWidth+1')
  p.locator('#portal-modal').screenshot(path=str(out/'history-mobile.png'))
  # Failed fresh read removes operational controls rather than retaining stale success.
  p.route('**/api/admin/claude-coverage',lambda r:r.fulfill(status=503,content_type='application/json',body='{"error":"Synthetic unavailable"}'))
  p.locator('.coverage-admin [data-coverage-admin=open]').click();expect(p.locator('#portal-modal [role=alert]')).to_contain_text('Synthetic unavailable');expect(p.locator('[data-coverage-admin=edit]')).to_have_count(0)
  assert configuration()==disabled and not errors and not external,(errors,external)
  summary={'noUnchosenDefaults':True,'keyboardCancelDoesNotPublish':True,'unconfiguredBasisBlocksEnable':True,'explicitPublishAndDisableConfirmation':True,'concurrentAdminVersionConflict':True,'clientReceivesNewPolicy':True,'oldClientSamplingStopsWithoutErasingLease':True,'immutableHistoryAndEscapedTerms':True,'failedReadRemovesControls':True,'mobileDialogNoHorizontalOverflow':True,'javascriptErrors':errors,'externalRequests':external,'productionPolicyChanged':False,'hostNetworkModified':False}
  (out/'summary.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n');print(json.dumps(summary,ensure_ascii=False));browser.close()
finally:case.doCleanups();ClaudeCoverage.tearDownClass()
