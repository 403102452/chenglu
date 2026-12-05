"""Production native model -> Node gateway -> Python ledger, with fake guard only."""
import base64,json,os,subprocess,sys,tempfile,time,uuid
from pathlib import Path
root=Path(__file__).resolve().parents[1];site=root.parent/'澄路官网'
sys.path[:0]=[str(site),str(site/'tests')]
from test_claude_coverage import ClaudeCoverage,app

ClaudeCoverage.setUpClass();case=ClaudeCoverage();case.setUp();gateway=None
try:
 case.now=int(time.time()*1000)
 order,account,device,claim=case.fixture();case.configure(sampleSeconds=5,leaseSeconds=60)
 with app.connect() as c:
  row=c.execute('SELECT * FROM client_reputation_receipts WHERE id=?',(claim['receipt_id'],)).fetchone()
  receipt=app.client_authority._open(app.DATA,row['id'],row['sealed_envelope'])
 payload=json.loads(base64.b64decode(receipt['payload']))
 with tempfile.TemporaryDirectory(prefix='chenglu-native-coverage-') as folder:
  folder=Path(folder);config=folder/'website-authority.json'
  config.write_text(json.dumps({'origin':case.base,'publicKeyPEM':app.client_authority.public_key(app.DATA),'instanceId':str(uuid.uuid4()),'localTest':True}));config.chmod(0o600)
  script="const {createWebsiteGateway}=await import(process.argv[1]);const a=createWebsiteGateway({folder:process.argv[2]});a.server.listen(0,'127.0.0.1',()=>console.log(a.server.address().port));process.on('SIGTERM',()=>{a.server.closeAllConnections();a.server.close(()=>process.exit(0))});"
  gateway=subprocess.Popen([str(root/'Resources/node'),'--input-type=module','-e',script,(root/'Business/src/website-gateway.mjs').as_uri(),str(folder)],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
  port=int(gateway.stdout.readline().strip());fixture=folder/'fixture.json'
  fixture.write_text(json.dumps({'origin':'http://127.0.0.1:'+str(port),'deviceID':device['deviceId'],'keyPEM':app.client_authority.public_key(app.DATA),'token':device['deviceToken'],'receipt':receipt,'reportID':payload['reportId'],'sourceDigest':payload['sourceDigest']}));fixture.chmod(0o600)
  result=subprocess.run([str(root/'.build/coverage-chain-tests'),str(fixture)],capture_output=True,text=True,timeout=60)
  # Only fixed PASS summaries are allowed out of the credential-bearing fixture.
  for line in result.stdout.splitlines():
   if line.startswith('PASS ') or line.startswith('7 native/'):print(line)
  if result.returncode:raise RuntimeError('Native coverage chain failed; process code '+str(result.returncode))
  with app.connect() as c:
   rows=c.execute('SELECT * FROM claude_coverages WHERE order_id=?',(order,)).fetchall();assert len(rows)==1 and rows[0]['phase']=='stopped' and rows[0]['sequence']==2
   samples=c.execute('SELECT sequence,accepted FROM claude_coverage_samples WHERE coverage_id=? ORDER BY sequence',(rows[0]['id'],)).fetchall();assert [tuple(r) for r in samples]==[(0,1),(1,1),(2,0)]
  print('PASS server has exactly enrollment, one accepted pulse, and stop; no replay extension')
finally:
 if gateway:
  gateway.terminate()
  try:gateway.wait(timeout=5)
  except subprocess.TimeoutExpired:gateway.kill();gateway.wait()
  if gateway.stdout:gateway.stdout.close()
 case.doCleanups();ClaudeCoverage.tearDownClass()
