"""Portal module readiness and recoverable resource failure, isolated local data only."""
import json,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path[:0]=[str(ROOT),str(ROOT/'tests')]
import test_workflow as fixture
from playwright.sync_api import sync_playwright,expect

def run():
    fixture.Workflow.setUpClass();errors=[];steps=[]
    try:
        with sync_playwright() as pw:
            browser=pw.chromium.launch(headless=True,executable_path='/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge')
            for round in range(5):
                context=browser.new_context();page=context.new_page();page.on('pageerror',lambda e:errors.append(str(e)))
                context.route('**/*',lambda r:r.continue_() if r.request.url.startswith(fixture.Workflow.base+'/') else r.abort())
                page.goto(fixture.Workflow.base+'/admin.html')
                expect(page.locator('form[data-form=auth]')).to_be_visible()
                page.locator('[name=email]').fill('admin@example.test');page.locator('[name=password]').fill('Test-admin-93751');page.locator('form[data-form=auth] [type=submit]').click()
                expect(page.locator('.side-nav')).to_be_visible();context.close()
            assert not errors,errors;steps.append('five fresh admin pages load all modules before login')
            context=browser.new_context();page=context.new_page()
            context.route('**/*',lambda r:r.continue_() if r.request.url.startswith(fixture.Workflow.base+'/') else r.abort())
            page.route('**/integrations-ui.js',lambda r:r.abort())
            page.goto(fixture.Workflow.base+'/admin.html')
            expect(page.get_by_role('heading',name='页面未能完整打开')).to_be_visible();expect(page.locator('form[data-form=auth]')).to_have_count(0)
            steps.append('missing required module shows recovery instead of broken login form')
            page.unroute('**/integrations-ui.js');page.get_by_role('link',name='重新加载').click()
            expect(page.locator('form[data-form=auth]')).to_be_visible();steps.append('reload after resource recovery restores login')
            browser.close()
    finally:fixture.Workflow.tearDownClass()
    report={'passed':True,'steps':steps,'normal_page_errors':errors,'external_services_called':False}
    (ROOT/'test-output/portal-boot.json').write_text(json.dumps(report,ensure_ascii=False,indent=2));print(json.dumps(report,ensure_ascii=False))
if __name__=='__main__':run()
