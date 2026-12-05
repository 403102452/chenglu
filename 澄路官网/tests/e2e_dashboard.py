"""Isolated local UI acceptance. No external service or real customer data."""
import json,os,sys,tempfile,threading
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
import server as app
from playwright.sync_api import sync_playwright,expect
OUT=ROOT/'test-output/dashboard-ui';OUT.mkdir(parents=True,exist_ok=True)
with tempfile.TemporaryDirectory(prefix='chenglu-dashboard-') as temp:
 folder=Path(temp);cfg=folder/'config.json';cfg.write_text(json.dumps({'auth_mail':{'registration_mode':'password','enabled':False}}));cfg.chmod(0o600);os.environ['CHENGLU_INTEGRATIONS']=str(cfg)
 os.environ['CHENGLU_FREE_IP_DATA']=str(ROOT/'.data/free-ip/snapshot.json')
 app.DATA=folder/'data';app.DB=app.DATA/'db.sqlite';app.initialize()
 with app.connect() as c:
  for ident,role in [('admin','admin'),('customer','customer')]:c.execute('INSERT INTO users VALUES(?,?,?,?,?)',(ident,ident+'@example.test',app.password_hash('Dashboard-test-98765'),role,app.now()))
 server=app.ApplicationServer(('127.0.0.1',0),app.Handler);port=server.server_address[1];origin=f'http://127.0.0.1:{port}';server.allowed_hosts={f'127.0.0.1:{port}'}
 threading.Thread(target=server.serve_forever,daemon=True).start();errors=[];outside=[];steps=[]
 try:
  with sync_playwright() as pw:
   browser=pw.chromium.launch(headless=True,executable_path=os.environ.get('CHROME_EXECUTABLE'))
   for role in ('admin','customer'):
    context=browser.new_context(viewport={'width':1440,'height':1050});page=context.new_page();page.on('pageerror',lambda e:errors.append(str(e)))
    def route(r):
     if r.request.url.startswith(origin+'/'):r.continue_()
     else:outside.append(r.request.url);r.abort()
    context.route('**/*',route)
    page.goto(origin+('/admin.html' if role=='admin' else '/account.html'))
    page.locator('[name=email]').fill(role+'@example.test');page.locator('[name=password]').fill('Dashboard-test-98765');page.locator('form[data-form=auth] [type=submit]').click()
    expect(page.locator('.side-nav')).to_be_visible()
    if role=='admin':
     expect(page.locator('[data-operations-dashboard]')).to_be_visible();expect(page.locator('[data-supply-dashboard]')).to_be_visible()
     expect(page.get_by_text('已登记外部收款',exact=True)).to_be_visible();expect(page.get_by_text('已核实收款',exact=True)).to_have_count(0)
     page.screenshot(path=str(OUT/'admin-desktop.png'),full_page=True)
     page.get_by_role('button',name='查看充值与账务',exact=True).click();expect(page.get_by_role('heading',name='充值核实',exact=True)).to_be_visible()
     page.locator('.side-nav [data-view="overview"]').click();page.set_viewport_size({'width':390,'height':844});expect(page.locator('[data-operations-dashboard]')).to_be_visible()
     assert page.evaluate('document.documentElement.scrollWidth <= innerWidth+1');page.screenshot(path=str(OUT/'admin-mobile.png'),full_page=True)
     page.set_viewport_size({'width':1440,'height':1050});page.locator('.side-nav [data-view="integrations"]').click()
     expect(page.get_by_text('已启用邮箱账号与密码注册，无需网站发信。',exact=True)).to_be_visible();expect(page.get_by_text('生产模式下未接通发信时不开放新客户注册',exact=False)).to_have_count(0)
     steps+=['admin funds and supply summary','finance shortcut','390px no horizontal overflow','password registration readiness matches runtime']
    else:
     expect(page.get_by_role('heading',name='采购支出',exact=True)).to_have_count(0)
     expect(page.locator('[data-operations-dashboard]')).to_have_count(0)
     page.screenshot(path=str(OUT/'customer.png'),full_page=True);steps.append('customer cannot see procurement or admin dashboard')
    context.close()
   browser.close()
  assert not errors,errors;assert not outside,outside
  result={'steps':steps,'javascript_errors':errors,'external_requests':outside,'scope':'isolated database and browser contexts; no real registration/payment'}
  (OUT/'result.json').write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n');print(json.dumps(result,ensure_ascii=False))
 finally:server.shutdown();server.server_close()
