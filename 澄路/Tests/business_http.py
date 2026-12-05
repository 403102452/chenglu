"""UI and root-guard transport contract; own loopback listeners only."""
import json,subprocess,threading,time
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
TOKEN='synthetic_business_http_bearer_0123456789'
checks=[]
def check(name,passed):
    assert passed,name
    checks.append(name);print('PASS',name,flush=True)

class Handler(BaseHTTPRequestHandler):
    def log_message(self,*args):pass
    def do_POST(self):self.do_GET()
    def do_GET(self):
        body=self.rfile.read(int(self.headers.get('Content-Length','0')))
        self.server.requests.append((self.command,self.path,dict(self.headers),body))
        route=self.path.rsplit('/',1)[-1]
        status=int(route) if route.isdigit() else 200
        response=b'{"data":{"ok":true}}'
        if route=='bad-json':response=b'bad-json'
        if route=='wrong-shape':response=b'{"ok":true}'
        if route=='oversized':response=json.dumps({'data':{'padding':'x'*(4*1024*1024)}}).encode()
        if route=='health':time.sleep(5)
        try:
            self.send_response(status)
            if 300<=status<400:self.send_header('Location',self.server.destination+'/never-receive')
            self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(response)))
            self.send_header('Set-Cookie','fixture-cookie=not-shared; Path=/');self.end_headers();self.wfile.write(response)
        except (BrokenPipeError,ConnectionResetError):pass

def probe(mode,origin,path,post=False,repeat=1):
    result=subprocess.run([str(ROOT/'.build/business-http-tests')],input=json.dumps({'mode':mode,'origin':origin,'path':path,'post':'yes' if post else 'no','repeat':str(repeat)}),text=True,capture_output=True,timeout=10)
    assert result.returncode==0,'transport probe failed'
    assert TOKEN not in result.stdout+result.stderr,'token logged'
    return json.loads(result.stdout)

target=ThreadingHTTPServer(('127.0.0.1',0),Handler);source=ThreadingHTTPServer(('127.0.0.1',0),Handler)
origin='http://127.0.0.1:'+str(source.server_port)
for server in (source,target):
    server.requests=[];server.destination='http://127.0.0.1:'+str(target.server_port)
    threading.Thread(target=server.serve_forever,daemon=True).start()
try:
    for mode in ('async','blocking'):
        for post in (False,True):
            result=probe(mode,origin,'/device/usage',post)
            method,path,headers,body=source.requests[-1]
            check(mode+': preserves request and unwraps response '+str(post),result['accepted'] and result['correctData'] and path=='/api/device/usage' and headers.get('Authorization')=='Bearer '+TOKEN and method==('POST' if post else 'GET') and (json.loads(body)=={'counter':7} if post else body==b''))
        cookie_start=len(source.requests)
        cookie_result=probe(mode,origin,'/device/usage',repeat=2)
        check(mode+': same process does not reuse response cookies',cookie_result['accepted'] and len(source.requests)==cookie_start+2 and all(not r[2].get('Cookie') for r in source.requests[cookie_start:]))
        check(mode+': preserves strict guard HTTP 200 requirement',probe(mode,origin,'/device/201')['accepted']==(mode=='async'))
        for status in (301,302,303,307,308):
            check(mode+': rejects redirect '+str(status),not probe(mode,origin,'/device/'+str(status),True)['accepted'])
        check(mode+': never follows bearer redirect',not target.requests)
        for route in ('401','403','500','bad-json','wrong-shape','oversized'):
            check(mode+': rejects '+route,not probe(mode,origin,'/device/'+route)['accepted'])
        count=len(source.requests)
        for path in ('//device/config','/../device/config','/device/config?next=remote','/device/config#fragment','/device/%2e%2e'):
            check(mode+': rejects noncanonical API path',not probe(mode,origin,path)['accepted'])
        for invalid in ('https://example.invalid','http://localhost:19443','http://user@127.0.0.1:'+str(source.server_port),origin+'/path',origin+'/?next=remote'):
            check(mode+': rejects noncanonical origin',not probe(mode,invalid,'/device/config')['accepted'])
        check(mode+': invalid addresses sent no requests',len(source.requests)==count)
        timeout=probe(mode,origin,'/health')
        check(mode+': request timeout remains bounded',not timeout['accepted'] and 1<=timeout['elapsed']<6)
    check('requests do not share cookies from prior responses',all(not r[2].get('Cookie') for r in source.requests))
    summary={'checks':checks,'count':len(checks),'redirectTargetRequests':len(target.requests),'rootGuardInstalledOrStarted':False,'realCredentialsUsed':False,'hostNetworkModified':False}
    (ROOT/'test-output/business-http-summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print(str(len(checks))+' shared UI/guard transport checks passed',flush=True)
finally:
    for server in (source,target):server.shutdown();server.server_close()
