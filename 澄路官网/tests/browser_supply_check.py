"""Owned local UI + worker protocol; synthetic platform report, no external signup."""
import json,os,sys,tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from test_supply_automation import SupplyAutomation,worker
from playwright.sync_api import sync_playwright,expect
SupplyAutomation.setUpClass();case=SupplyAutomation();case.setUp();batch,account=case.batch();out=Path('test-output/supply-automation');out.mkdir(parents=True,exist_ok=True)
try:
 with tempfile.TemporaryDirectory() as d, sync_playwright() as pw:
  password=Path(d)/'password';password.write_text('Test-admin-93751');password.chmod(0o600)
  client=worker.Portal({'portal':{'base_url':case.base,'email':'admin@example.test','password_file':str(password)}})
  browser=pw.chromium.launch(headless=True,channel='msedge');page=browser.new_page(viewport={'width':1440,'height':1000});errors=[];page.on('pageerror',lambda e:errors.append(str(e)))
  page.goto(case.base+'/admin.html');f=page.locator('form[data-form=auth]');f.locator('[name=email]').fill('admin@example.test');f.locator('[name=password]').fill('Test-admin-93751');f.locator('[type=submit]').click();page.locator('.side-nav [data-view=supply]').click()
  expect(page.locator('#workspace')).to_contain_text('自动注册与存活检查');page.locator('[data-supply-enqueue=register]').first.click();page.locator('form[data-form=access-supply-enqueue] [type=submit]').click();expect(page.locator('#portal-modal')).not_to_be_visible();expect(page.locator('#workspace')).to_contain_text('等待执行器')
  task=client.post('/api/admin/supply/claim',{'worker_id':'isolated-ui-worker'})['task'];result=case.payload(task)['result'];client.complete(task,result);client.complete(task,result)
  expect(page.locator('#workspace')).to_contain_text('official identity verified',timeout=15000);expect(page.locator('body')).not_to_contain_text('TEST_PRIVATE_SESSION')
  page.locator('[data-supply-enqueue=health]').first.click();page.locator('form[data-form=access-supply-enqueue] [type=submit]').click();expect(page.locator('#portal-modal')).not_to_be_visible()
  health=client.post('/api/admin/supply/claim',{'worker_id':'isolated-ui-worker'})['task'];assert health['profile_id']==task['profile_id'];client.complete(health,{'outcome':'login_required','note':'test session expired; not banned'})
  expect(page.locator('#workspace')).to_contain_text('需要重新登录',timeout=15000)
  page.locator('[data-supply-schedule]').first.click();f=page.locator('form[data-form=access-supply-schedule]');f.locator('[name=hours]').select_option('24');f.locator('[type=submit]').click();expect(page.locator('#portal-modal')).not_to_be_visible();expect(page.locator('[data-supply-schedule]').first).to_contain_text('24')
  page.screenshot(path=str(out/'账号供给自动化-桌面.png'),full_page=True)
  page.set_viewport_size({'width':390,'height':844});page.screenshot(path=str(out/'账号供给自动化-手机.png'),full_page=True);assert page.evaluate('document.documentElement.scrollWidth<=innerWidth+1')
  assert not errors,errors;browser.close();client.close()
  print(json.dumps({'queue_from_ui':'passed','worker_result_to_ui_without_reload':'passed','credential_privacy':'passed','health_report_and_daily_schedule':'passed','mobile_no_overflow':'passed','javascript_errors':errors,'real_platform_registration':'not_run'},ensure_ascii=False))
finally:SupplyAutomation.tearDownClass()
