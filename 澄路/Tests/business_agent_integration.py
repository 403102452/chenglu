"""Disposable user-domain launchd job; no login item, root service or network setting changes."""
from pathlib import Path
import json, os, plistlib, shutil, signal, socket, subprocess, tempfile, time, urllib.request
ROOT=Path(__file__).resolve().parents[1]
NODE=ROOT/'dist/澄路.app/Contents/Resources/node'
passed=[]
def check(name,value):
    if not value:raise AssertionError(name)
    passed.append(name);print('PASS',name,flush=True)
def launch(*args):return subprocess.run(['/bin/launchctl',*args],capture_output=True,text=True,timeout=12)
with socket.socket() as sock:
    sock.bind(('127.0.0.1',0));port=sock.getsockname()[1]
folder=Path(tempfile.mkdtemp(prefix='chenglu-agent-test-'));target=None
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
def request(path,body=None):
    req=urllib.request.Request(f'http://127.0.0.1:{port}/api'+path,data=None if body is None else json.dumps(body).encode(),headers={'Content-Type':'application/json'})
    with opener.open(req,timeout=2) as response:return json.load(response)['data']
def health():
    try:return request('/health')
    except Exception:return None
def wait_for(predicate,seconds=18):
    end=time.monotonic()+seconds
    while time.monotonic()<end:
        result=predicate()
        if result:return result
        time.sleep(.2)
    raise TimeoutError('Expected background state did not arrive')
try:
    spec=json.loads(subprocess.check_output([str(ROOT/'.build/core-tests'),'--business-agent-fixture',str(folder),str(port),str(NODE)],text=True))
    # Production now refreshes public screening feeds on CLI startup. Keep this
    # disposable launchd test offline without changing production behavior.
    # Only this job receives the preload; no global environment/trust changes.
    preload=folder/'offline-fetch.mjs';marker=folder/'offline-fetch-loaded.txt'
    preload.write_text("import {appendFileSync} from 'node:fs';\n"
        +"appendFileSync("+json.dumps(str(marker))+",String(process.pid)+'\\n');\n"
        +"const original=globalThis.fetch; globalThis.fetch=async(input,options)=>{"
        +"const url=new URL(typeof input==='string'||input instanceof URL?input:input.url);"
        +"if(url.hostname!=='127.0.0.1')throw new Error('Isolated fixture denies public fetch');"
        +"return original(input,options)};\n")
    plist=Path(spec['plist']);job=plistlib.loads(plist.read_bytes())
    job['EnvironmentVariables']['NODE_OPTIONS']='--import='+preload.as_uri()
    plist.write_bytes(plistlib.dumps(job))
    target=f'gui/{os.getuid()}/{spec["label"]}'
    before=subprocess.check_output(['/usr/sbin/scutil','--proxy'])
    result=launch('bootstrap',f'gui/{os.getuid()}',spec['plist'])
    check('独立业务后台注册到当前用户域',result.returncode==0)
    first=wait_for(health)
    check('后台以本机实例与受管理身份响应',first['managed'] and first['mode']=='local-sandbox' and first['pid']>1)
    check('后台独立于启动客户端进程',int(subprocess.check_output(['/bin/ps','-p',str(first['pid']),'-o','ppid=']).strip())==1)
    password='Isolated-agent-test-password-42'
    user=request('/register',{'email':'agent@example.test','password':password})
    os.kill(first['pid'],signal.SIGKILL)
    restarted=wait_for(lambda:(lambda h:h if h and h['pid']!=first['pid'] else None)(health()))
    check('进程崩溃后系统自动重启同一实例',restarted['instanceId']==first['instanceId'])
    check('初次启动和重启均加载禁止公网请求的测试替身',
          {str(first['pid']),str(restarted['pid'])}.issubset(set(marker.read_text().splitlines())))
    login=request('/login',{'email':'agent@example.test','password':password})
    check('后台重启保留原有账户数据库',login['user']['email']=='agent@example.test')
    result=launch('bootout',target)
    if result.returncode != 0:raise AssertionError('bootout failed: '+result.stderr[:300])
    wait_for(lambda:launch('print',target).returncode!=0,seconds=5)
    check('停止后台后撤销用户域登记',launch('print',target).returncode!=0)
    wait_for(lambda:not health(),seconds=10)
    check('停止后本机端口不再提供服务',not health())
    check('后台测试未改变系统代理',subprocess.check_output(['/usr/sbin/scutil','--proxy'])==before)
finally:
    if target:
        launch('bootout',target)
        if launch('print',target).returncode==0:raise RuntimeError(f'测试后台仍登记，保留现场：{folder}')
    if health():raise RuntimeError(f'测试后台仍有响应，保留现场：{folder}')
    shutil.rmtree(folder)
(ROOT/'test-output/business-agent-integration.json').write_text(json.dumps({'passed':passed,'count':len(passed),'scope':'disposable user launchd job; loopback; no login item or system network mutation'},ensure_ascii=False,indent=2))
print(f'{len(passed)} background integration checks passed')
