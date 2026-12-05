"""Real Node ingress + real website SQLite/HTTP; loopback only, no system networking."""
import base64,copy,json,os,select,socket,subprocess,time,unittest,uuid,threading
from pathlib import Path
from unittest.mock import patch
import test_service_lifecycle as lifecycle
import test_workflow as base
import ingress_authority as ingress
from operations import OpsError
app=base.app
POLICY={'monthlyBytes':1000000,'rateMbps':100,'connections':2,'overage':'suspend','existingConnections':'disconnect','graceSeconds':None,'video':'unspecified','downloads':'allowed'}

class WebsiteIngress(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        base.Workflow.setUpClass.__func__(cls)
        cls.folder=app.DATA/'ingress';cls.folder.mkdir(mode=0o700)
        cls.err=(app.DATA/'fixture-stderr.txt').open('wb')
        node=Path(__file__).resolve().parents[2]/'澄路/Resources/node'
        cls.proc=subprocess.Popen([str(node),str(Path(__file__).with_name('ingress_fixture.mjs')),str(cls.folder)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=cls.err)
        if not select.select([cls.proc.stdout],[],[],15)[0]:raise RuntimeError('Local ingress fixture failed to start')
        cls.ports=json.loads(cls.proc.stdout.readline())
        cls.cfg={'directory':str(cls.folder),'server':'127.0.0.1','port':cls.ports['port'],'tls':False,'expectedIPv4':'8.8.4.4'}
        cls.cfgpath=app.DATA/'ingress-config.json';cls.cfgpath.write_text(json.dumps(cls.cfg));cls.cfgpath.chmod(0o600)
    @classmethod
    def tearDownClass(cls):
        cls.proc.stdin.close()
        try:cls.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:cls.proc.terminate();cls.proc.wait(timeout=5)
        cls.proc.stdout.close();cls.err.close();base.Workflow.tearDownClass.__func__(cls)
    def setUp(self):
        self.env=patch.dict(os.environ,{'CHENGLU_CLIENT_AUTHORITY':'1','CHENGLU_INGRESS_CONFIG':str(self.cfgpath)})
        self.env.start();self.addCleanup(self.env.stop)
        with app.connect() as c:c.execute('DELETE FROM rate_limits')
        self.worker=ingress.Worker(app.connect,app.DATA,self.cfg)
    order=lifecycle.Lifecycle.order
    action=lifecycle.Lifecycle.action
    new=lifecycle.Lifecycle.new
    pay=lifecycle.Lifecycle.pay
    license=lifecycle.Lifecycle.license
    device=lifecycle.Lifecycle.device
    config=lifecycle.Lifecycle.config
    update=lifecycle.Lifecycle.update
    def prepare(self,policy=None):
        i=self.new()
        code,r=self.action(i,'network_terms',True,policy=policy or POLICY,confirmed=True);self.assertEqual(code,200,r)
        self.assertEqual(self.order(i)['status'],'quoted');self.assertEqual(self.action(i,'accept_quote')[0],200)
        self.pay(i);l=self.license(i);d=self.device(l)
        return i,l,d
    def request(self,l,key=None):
        return self.admin.call('/api/admin/network/ingress/provision',{'licenseId':l['id'],'name':'共享固定出口','requestKey':key or str(uuid.uuid4()),'confirmed':True})
    def provision(self,policy=None):
        i,l,d=self.prepare(policy);code,r=self.request(l);self.assertEqual(code,200,r);j=r['job']
        self.worker.sync(j['id']);self.assertEqual(self.job(j)['state'],'active')
        e=self.config(d)['exits'][0]
        return i,l,d,j,e['provider']['proxies'][0]
    def job(self,j):return next(x for x in self.admin.call('/api/admin/network/ingress')[1]['jobs'] if x['id']==j['id'])
    def row(self,j):
        with app.connect() as c:return dict(c.execute('SELECT * FROM ingress_jobs WHERE id=?',(j['id'],)).fetchone())
    def tunnel(self,p):
        s=socket.create_connection(('127.0.0.1',self.ports['port']),timeout=3);self.addCleanup(s.close)
        auth=base64.b64encode((p['username']+':'+p['password']).encode()).decode()
        s.sendall(('CONNECT 127.0.0.1:'+str(self.ports['target'])+' HTTP/1.1\r\nHost: 127.0.0.1\r\nProxy-Authorization: Basic '+auth+'\r\n\r\n').encode())
        data=b''
        while b'\r\n\r\n' not in data:
            part=s.recv(4096)
            if not part:break
            data+=part
        return s,data.split(b'\r\n',1)[0]
    def echo(self,s,body):
        s.sendall(body);data=b''
        while len(data)<len(body):
            chunk=s.recv(4096)
            if not chunk:break
            data+=chunk
        self.assertEqual(data,body)
    def settled(self,j):
        for _ in range(80):
            self.worker.sync(j['id'])
            if self.job(j)['state']=='stopped':return
            time.sleep(.025)
        self.fail('Ingress did not confirm zero connections')

    def test_order_terms_roles_reaccept_and_locked_after_payment(self):
        i=self.new();version=self.order(i)['version']
        self.assertEqual(self.action(i,'network_terms',policy=POLICY,confirmed=True)[0],403)
        self.assertEqual(self.other.call('/api/admin/orders/'+i+'/action',{'action':'network_terms','version':version,'policy':POLICY,'confirmed':True})[0],403)
        code,r=self.action(i,'network_terms',True,policy=POLICY,confirmed=True);self.assertEqual(code,200,r)
        self.assertEqual(r['order']['network_terms'],POLICY);self.assertEqual(r['order']['status'],'quoted')
        self.assertEqual(self.admin.call('/api/admin/orders/'+i+'/action',{'action':'network_terms','version':version,'policy':POLICY,'confirmed':True})[0],409)
        self.assertEqual(self.action(i,'accept_quote')[0],200);self.pay(i)
        self.assertEqual(self.action(i,'network_terms',True,policy=POLICY,confirmed=True)[0],409)

    def test_provision_requires_paid_terms_not_ui_defaults(self):
        i=self.new();self.pay(i);l=self.license(i);self.assertEqual(self.request(l)[0],409)
        i,l,d=self.prepare(dict(POLICY,video='excluded'));self.assertEqual(self.request(l)[0],409)
        with patch.dict(os.environ,{'CHENGLU_INGRESS_CONFIG':''}):self.assertEqual(self.request(l)[0],503)

    def test_idempotent_outbox_is_private_and_not_delivered_before_ack(self):
        i,l,d=self.prepare();key=str(uuid.uuid4());code,r=self.request(l,key);self.assertEqual(code,200,r)
        self.assertEqual(self.request(l,key)[1],r);self.assertEqual(self.config(d)['exits'],[])
        self.assertEqual(self.customer.call('/api/admin/network/ingress/provision',{})[0],403)
        self.assertNotIn(r['job']['id'],json.dumps(self.other.call('/api/network/ingress')[1]))
        self.worker.sync(r['job']['id']);p=self.config(d)['exits'][0]['provider']['proxies'][0]
        self.assertNotIn(p['password'],json.dumps(self.admin.call('/api/admin/network/ingress')[1]))
        self.assertNotIn(p['username'],json.dumps(self.order(i)))
        self.assertNotIn(p['password'],self.row(r['job'])['secret'])

    def test_two_users_share_exit_actual_meter_and_connection_limit(self):
        a=self.provision(dict(POLICY,connections=1));b=self.provision(dict(POLICY,connections=1))
        sa,ra=self.tunnel(a[4]);sb,rb=self.tunnel(b[4]);self.assertIn(b'200',ra);self.assertIn(b'200',rb)
        self.echo(sa,b'abcdefgh');self.echo(sb,b'xy')
        self.assertIn(b'429',self.tunnel(a[4])[1])
        self.worker.sync(a[3]['id']);self.worker.sync(b[3]['id'])
        self.assertEqual(self.job(a[3])['usage']['uploadBytes'],8);self.assertEqual(self.job(b[3])['usage']['uploadBytes'],2)
        self.assertEqual(self.config(a[2])['exits'][0]['expectedIPv4'],self.config(b[2])['exits'][0]['expectedIPv4'])
        self.assertNotIn('source',self.config(a[2])['exits'][0])

    def test_cancel_closes_only_a_and_blocks_new_connections_with_receipt(self):
        a=self.provision();b=self.provision();sa,_=self.tunnel(a[4]);sb,_=self.tunnel(b[4])
        code,r=self.admin.call('/api/admin/network/ingress/cancel',{'id':a[3]['id'],'confirmed':True});self.assertEqual(code,200,r)
        self.assertEqual(self.config(a[2])['exits'],[])
        self.settled(a[3]);self.assertEqual(sa.recv(1),b'');self.assertIn(b'407',self.tunnel(a[4])[1]);self.echo(sb,b'b-remains-online')
        with app.connect() as c:
            task=c.execute("SELECT * FROM upstream_tasks WHERE dedupe=?",(a[3]['id']+':cancel',)).fetchone()
            self.assertEqual(task['state'],'completed');self.assertIn('local-owner-unix-socket',task['receipt'])
        self.assertEqual(len(self.config(b[2])['exits']),1)

    def test_network_refund_waits_for_real_revoke_ack_software_stays(self):
        i,l,d,j,p=self.provision();s,_=self.tunnel(p)
        self.assertEqual(self.action(i,'component_refund',kind='network',reason='isolated test')[0],200)
        refund=self.order(i)['component_refunds'][0]
        args=dict(refund_id=refund['id'],amount_cents=2000,reference='LOCAL-FIXTURE-NO-PAYMENT',confirmed=True)
        self.assertEqual(self.action(i,'complete_component_refund',True,**args)[0],409)
        self.settled(j);self.assertEqual(s.recv(1),b'');self.assertIn(b'407',self.tunnel(p)[1])
        self.assertEqual(self.action(i,'complete_component_refund',True,**args)[0],200)
        self.assertEqual(self.config(d)['exits'],[])

    def test_lost_open_response_retry_does_not_rotate_or_duplicate(self):
        i,l,d=self.prepare();_,r=self.request(l);j=r['job'];calls=[]
        def lost(cfg,body):
            calls.append(body['action']);value=ingress.control(cfg,body)
            if body['action']=='put-user':raise ingress.ControlError()
            return value
        worker=ingress.Worker(app.connect,app.DATA,self.cfg,rpc=lost)
        with self.assertRaises(ingress.ControlError):worker.sync(j['id'])
        self.assertEqual(self.config(d)['exits'],[])
        self.worker.sync(j['id']);self.assertEqual(self.row(j)['remote_epoch'],1)
        self.worker.sync(j['id']);self.assertEqual(self.row(j)['remote_epoch'],1)
        self.assertEqual(len(self.config(d)['exits']),1)

    def test_cancel_while_grant_in_flight_wins(self):
        i,l,d=self.prepare();_,r=self.request(l);j=r['job']
        def race(cfg,body):
            value=ingress.control(cfg,body)
            if body['action']=='put-user':
                self.assertEqual(self.admin.call('/api/admin/network/ingress/cancel',{'id':j['id'],'confirmed':True})[0],200)
            return value
        ingress.Worker(app.connect,app.DATA,self.cfg,rpc=race).sync(j['id'])
        self.settled(j);self.assertEqual(self.config(d)['exits'],[]);self.assertFalse(self.job(j)['enabled'])

    def test_missing_or_rotated_allocated_user_never_recreated(self):
        i,l,d,j,p=self.provision();calls=[]
        def missing(cfg,body):calls.append(body['action']);raise ingress.ControlError(404)
        ingress.Worker(app.connect,app.DATA,self.cfg,rpc=missing).sync(j['id'])
        self.assertNotIn('put-user',calls);self.assertEqual(self.job(j)['state'],'review-required');self.assertEqual(self.config(d)['exits'],[])
        self.settled(j);self.assertIn(b'407',self.tunnel(p)[1])

    def test_stale_receipt_hides_exit_usage_and_no_fictional_zero(self):
        i,l,d,j,p=self.provision()
        with app.connect() as c:c.execute('UPDATE ingress_jobs SET checked=? WHERE id=?',(ingress.stamp()-16000,j['id']))
        self.assertEqual(self.config(d)['exits'],[]);self.assertIsNone(self.job(j)['usage']);self.assertIsNone(self.job(j)['connections'])
        self.worker.sync(j['id']);self.assertEqual(len(self.config(d)['exits']),1)

    def test_short_lease_renews_without_rotating_secret_or_resetting_usage(self):
        i,l,d,j,p=self.provision();s,_=self.tunnel(p);self.echo(s,b'keep-meter')
        row=self.row(j);v=ingress.control(self.cfg,{'action':'status','username':p['username']})
        ingress.control(self.cfg,{'action':'put-user','user':{'username':p['username'],'binding':row['binding'],'expectedRevision':v['revision'],'enabled':True,'expires':ingress.stamp()+1000,'policy':v['policy']}})
        self.worker.sync(j['id']);after=self.job(j)
        self.assertGreater(after['leaseExpiresAt'],ingress.stamp()+60000);self.assertLessEqual(after['leaseExpiresAt'],ingress.stamp()+90000)
        self.assertEqual(self.row(j)['remote_epoch'],1);self.assertGreaterEqual(after['usage']['uploadBytes'],10);self.echo(s,b'kept')

    def test_bad_binding_never_delivered_and_config_change_never_migrates(self):
        i,l,d=self.prepare();_,r=self.request(l);j=r['job']
        def wrong(cfg,body):
            v=ingress.control(cfg,body);v['binding']='cl_'+'0'*64;return v
        with self.assertRaises(OpsError):ingress.Worker(app.connect,app.DATA,self.cfg,rpc=wrong).sync(j['id'])
        self.assertEqual(self.config(d)['exits'],[])
        calls=[]
        ingress.Worker(app.connect,app.DATA,dict(self.cfg,port=12345),rpc=lambda *args:calls.append(args)).sync(j['id'])
        self.assertEqual(calls,[]);self.assertEqual(self.job(j)['state'],'review-required')

    def test_expired_network_stops_ingress_but_does_not_disable_software(self):
        i,l,d,j,p=self.provision();s,_=self.tunnel(p)
        with app.connect() as c:c.execute("UPDATE order_components SET expires=? WHERE order_id=? AND kind='network'",(int(time.time())-1,i))
        self.settled(j);self.assertEqual(s.recv(1),b'');self.assertIn(b'407',self.tunnel(p)[1]);self.assertEqual(self.config(d)['exits'],[])

    def test_grace_requires_zero_connections_before_refund_task_completion(self):
        i,l,d,j,p=self.provision(dict(POLICY,existingConnections='grace',graceSeconds=1));s,_=self.tunnel(p)
        self.assertEqual(self.admin.call('/api/admin/network/ingress/cancel',{'id':j['id'],'confirmed':True})[0],200)
        self.worker.sync(j['id']);self.assertEqual(self.job(j)['state'],'draining')
        self.assertIn(b'407',self.tunnel(p)[1]);self.echo(s,b'grace-only-existing')
        with app.connect() as c:self.assertEqual(c.execute('SELECT state FROM upstream_tasks WHERE dedupe=?',(j['id']+':cancel',)).fetchone()[0],'working')
        self.settled(j);self.assertEqual(s.recv(1),b'')

    def test_paid_renewal_uses_agreed_snapshot_and_keeps_same_credentials(self):
        i,l,d,j,p=self.provision()
        with app.connect() as c:c.execute("UPDATE orders SET status='delivered' WHERE id=?",(i,))
        renewal=self.new('renew-pro-month',i)
        self.assertEqual(self.action(renewal,'network_terms',True,policy=POLICY,confirmed=True)[0],200)
        self.assertEqual(self.action(renewal,'accept_quote')[0],200);self.pay(renewal)
        l=next(x for x in self.admin.call('/api/admin/client/licenses')[1]['licenses'] if x['id']==l['id'])
        self.assertEqual(self.update(l,'renew',order_id=renewal)[0],200)
        self.worker.sync(j['id']);self.assertEqual(self.row(j)['remote_epoch'],1)
        self.assertEqual(self.config(d)['exits'][0]['provider']['proxies'][0],p)

    def test_changed_upstream_policy_is_stopped_instead_of_accepted(self):
        i,l,d,j,p=self.provision();row=self.row(j);s,_=self.tunnel(p)
        v=ingress.control(self.cfg,{'action':'status','username':p['username']})
        ingress.control(self.cfg,{'action':'put-user','user':{'username':p['username'],'binding':row['binding'],'expectedRevision':v['revision'],'enabled':True,'expires':v['expires'],'policy':dict(v['policy'],connections=100,existingConnections='grace',graceSeconds=86400)}})
        self.settled(j);self.assertEqual(s.recv(1),b'');self.assertEqual(self.config(d)['exits'],[]);self.assertIn(b'407',self.tunnel(p)[1])

    def test_controller_outage_clears_stale_authority_and_preserves_error_privacy(self):
        i,l,d,j,p=self.provision()
        def unavailable(*args):raise RuntimeError('password='+p['password'])
        ingress.Worker(app.connect,app.DATA,self.cfg,rpc=unavailable).run_once()
        self.assertEqual(self.config(d)['exits'],[]);self.assertIsNone(self.job(j)['usage'])
        self.assertNotIn(p['password'],json.dumps(self.admin.call('/api/admin/network/ingress')[1]))
        self.worker.sync(j['id']);self.assertEqual(len(self.config(d)['exits']),1)

    def test_bounded_concurrent_real_grants_recheck_cancel_after_delayed_ack(self):
        jobs=[]
        for _ in range(8):
            _,l,_=self.prepare();code,result=self.request(l);self.assertEqual(code,200);jobs.append(result['job'])
        names={self.row(j)['username']:j['id'] for j in jobs}
        lock=threading.Lock();active=0;maximum=0;cancelled=None;inflight=set()
        def delayed(config,body):
            nonlocal active,maximum,cancelled
            username=body.get('username') or body['user']['username']
            with lock:
                self.assertNotIn(username,inflight);inflight.add(username);active+=1;maximum=max(maximum,active)
            try:
                time.sleep(.025);result=ingress.control(config,body)
                with lock:
                    if body['action']=='put-user' and username in names and cancelled is None:
                        cancelled=names[username]
                        with app.connect() as c:c.execute("UPDATE ingress_jobs SET cancelled=1,state='revoke-pending' WHERE id=?",(cancelled,))
                return result
            finally:
                with lock:active-=1;inflight.remove(username)
        worker=ingress.Worker(app.connect,app.DATA,self.cfg,rpc=delayed);worker.run_once()
        self.assertEqual(maximum,6);self.assertIsNotNone(cancelled)
        for j in jobs:
            self.assertEqual(self.row(j)['state'],'stopped' if j['id']==cancelled else 'active')
        # Restarting the scheduler preserves one credential epoch per assignment.
        self.worker.run_once()
        for username in names:
            result=ingress.control(self.cfg,{'action':'status','username':username})
            self.assertEqual(result['epoch'],1);self.assertEqual(result['enabled'],names[username]!=cancelled)

    def test_quota_notify_has_durable_history_independent_device_cursor_and_no_cutoff(self):
        i,l,d,j,p=self.provision(dict(POLICY,monthlyBytes=8,overage='notify'))
        def notification(after=None):
            body={'nonce':str(uuid.uuid4())}
            if after is not None:body['afterNetwork']=after
            code,result=base.Client(self.base).call('/api/client/device/notifications',body,headers={'Authorization':'Bearer '+d['deviceToken']})
            self.assertEqual(code,200,result)
            return json.loads(base64.b64decode(result['data']['payload'])),result['data'],body['nonce']
        initial,_,_=notification();s,status=self.tunnel(p);self.assertIn(b'200',status);self.echo(s,b'abcd');self.worker.sync(j['id'])
        value,envelope,nonce=notification(initial['network']['nextSequence'])
        self.assertEqual(len(value['network']['items']),1);self.assertEqual(value['items'],[]);self.assertEqual(self.job(j)['state'],'active');self.echo(s,b'more')
        self.assertEqual(len(self.order(i)['network_ingress'][0]['quotaNotices']),1)
        for _ in range(2):ingress.Worker(app.connect,app.DATA,self.cfg).sync(j['id'])
        self.assertEqual(len(self.job(j)['quotaNotices']),1);self.assertEqual(notification(value['network']['nextSequence'])[0]['network']['items'],[])
        self.assertEqual(self.other.call('/api/network/ingress')[1]['jobs'],[])
        for secret in (p['username'],p['password'],d['deviceToken'],'quotaBytes','period'):self.assertNotIn(secret,json.dumps(value))
        for bad in (-1,True,'1',1.5):
            code,_=base.Client(self.base).call('/api/client/device/notifications',{'nonce':str(uuid.uuid4()),'afterNetwork':bad},headers={'Authorization':'Bearer '+d['deviceToken']});self.assertEqual(code,400)
        reset,_,_=notification(999999);self.assertTrue(reset['network']['reset']);self.assertEqual(reset['network']['items'],[])
        probe=os.environ.get('CHENGLU_NOTIFICATION_PROBE')
        if probe:
            import tempfile
            with tempfile.TemporaryDirectory() as folder:
                path=Path(folder);(path/'feed.json').write_text(json.dumps(envelope));(path/'key.pem').write_text(app.client_authority.public_key(app.DATA))
                run=subprocess.run([probe,'--verify-network',str(path/'feed.json'),str(path/'key.pem'),d['deviceId'],nonce,str(value['issuedAt']),str(initial['network']['nextSequence'])],capture_output=True,text=True,timeout=10)
                self.assertEqual(run.returncode,0,run.stderr);self.assertIn('verified',run.stdout)

    def test_hard_quota_notice_matches_actual_rejection_and_is_not_repeated(self):
        _,_,_,j,p=self.provision(dict(POLICY,monthlyBytes=8));s,_=self.tunnel(p);self.echo(s,b'abcd')
        self.assertEqual(s.recv(1),b'');self.worker.sync(j['id'])
        self.assertEqual(self.job(j)['state'],'quota-exhausted');self.assertIn(b'403',self.tunnel(p)[1])
        notices=self.job(j)['quotaNotices'];self.assertEqual(len(notices),1);self.assertEqual(notices[0]['overage'],'suspend')
        self.worker.sync(j['id']);self.assertEqual(self.job(j)['quotaNotices'],notices)

    def test_quota_notice_failure_rolls_back_and_retries_without_revoking_access(self):
        _,_,_,j,p=self.provision(dict(POLICY,monthlyBytes=8,overage='notify'));s,_=self.tunnel(p);self.echo(s,b'abcd')
        original=ingress.network_notices.record
        def fail_after_write(*args):original(*args);raise RuntimeError('PRIVATE_DATABASE_DETAIL')
        with patch.object(ingress.network_notices,'record',side_effect=fail_after_write):self.worker.sync(j['id'])
        self.assertEqual(self.job(j)['state'],'active');self.assertEqual(self.job(j)['quotaNotices'],[]);self.echo(s,b'more')
        self.worker.sync(j['id']);self.worker.sync(j['id']);self.assertEqual(len(self.job(j)['quotaNotices']),1)


    def test_multi_entry_allocation_is_one_license_one_credential_and_no_silent_topology_migration(self):
        cfg=dict(self.cfg,tls=True,sni='ingress.example.test',entries=[{'server':'entry2.example.test','port':443}])
        # Configuration delivery only; public placeholders are never dialed. The control
        # channel is the existing isolated local executor.
        cfgpath=app.DATA/'multi-entry.json';cfgpath.write_text(json.dumps(cfg));cfgpath.chmod(0o600)
        with patch.dict(os.environ,{'CHENGLU_INGRESS_CONFIG':str(cfgpath)}):
            worker=ingress.Worker(app.connect,app.DATA,cfg)
            _,l,d=self.prepare();code,r=self.request(l);self.assertEqual(code,200,r);worker.sync(r['job']['id'])
            exits=self.config(d)['exits'];self.assertEqual(len(exits),1);nodes=exits[0]['provider']['proxies'];self.assertEqual(len(nodes),2)
            self.assertEqual(nodes[0]['username'],nodes[1]['username']);self.assertEqual(nodes[0]['password'],nodes[1]['password'])
            self.assertTrue(all(n['tls'] and n['sni']==cfg['sni'] and n['skip-cert-verify'] is False for n in nodes))
            import client_authority
            for bad in [True,0,None,'false']:
                with self.subTest(bad=bad),self.assertRaises(OpsError):client_authority.validate_provider({'proxies':[dict(nodes[0],**{'skip-cert-verify':bad})]})
            _,other_l,other_d=self.prepare();code,other=self.request(other_l);self.assertEqual(code,200,other);worker.sync(other['job']['id'])
            other_node=self.config(other_d)['exits'][0]['provider']['proxies'][0];self.assertNotEqual(nodes[0]['username'],other_node['username']);self.assertNotEqual(nodes[0]['password'],other_node['password'])
            changed=dict(cfg,entries=[{'server':'changed.example.test','port':443}]);ingress.Worker(app.connect,app.DATA,changed).sync(r['job']['id'])
            self.assertEqual(self.row(r['job'])['state'],'review-required')

class IngressValidation(unittest.TestCase):
    def test_explicit_terms_and_bounds(self):
        self.assertEqual(ingress.policy(POLICY),POLICY)
        for value in ({},dict(POLICY,connections=True),dict(POLICY,overage='unspecified'),dict(POLICY,existingConnections='grace'),dict(POLICY,graceSeconds=1),dict(POLICY,extra=True)):
            with self.subTest(value=value),self.assertRaises(OpsError):ingress.policy(value)
    def test_worker_once_uses_private_exclusive_lock_and_never_starts_a_server(self):
        import tempfile,fcntl
        from unittest.mock import Mock
        import ingress_worker
        with tempfile.TemporaryDirectory() as tmp:
            directory=Path(tmp);directory.chmod(0o700);db=directory/'chenglu.sqlite3';db.touch(mode=0o600)
            worker=Mock()
            with patch.object(ingress_worker.server,'DB',db),patch.object(ingress,'configuration',return_value={}),patch.object(ingress,'Worker',return_value=worker),patch('sys.argv',['ingress_worker.py','--once']):
                ingress_worker.main();worker.run_once.assert_called_once()
                lock=directory/'ingress-worker.lock';self.assertEqual(lock.stat().st_mode&0o777,0o600)
                with lock.open('r+') as handle:
                    fcntl.flock(handle,fcntl.LOCK_EX|fcntl.LOCK_NB)
                    with self.assertRaises(SystemExit):ingress_worker.main()
                worker.run_once.assert_called_once()
                lock.unlink();target=directory/'unrelated';target.write_text('preserve');lock.symlink_to(target)
                with self.assertRaises(OSError):ingress_worker.main()
                self.assertEqual(target.read_text(),'preserve')

    def test_configuration_private_file_and_no_plaintext_public_ingress(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            folder=Path(tmp);folder.chmod(0o700);file=folder/'config.json'
            cfg=dict(directory=tmp,server='entry.example.com',port=443,tls=False,expectedIPv4='8.8.4.4')
            file.write_text(json.dumps(cfg));file.chmod(0o600);env={'CHENGLU_INGRESS_CONFIG':str(file)}
            with self.assertRaises(OpsError):ingress.configuration(env)
            cfg['tls']=True;file.write_text(json.dumps(cfg));self.assertEqual(ingress.configuration(env),cfg)
            file.chmod(0o644)
            with self.assertRaises(OpsError):ingress.configuration(env)
            file.chmod(0o600);alias=folder/'alias';alias.symlink_to(file)
            with self.assertRaises(OpsError):ingress.configuration({'CHENGLU_INGRESS_CONFIG':str(alias)})
            cfg.update(server='127.0.0.1',tls=False);file.write_text(json.dumps(cfg))
            with self.assertRaises(OpsError):ingress.configuration(dict(env,CHENGLU_PRODUCTION='1'))

    def test_multi_entry_configuration_requires_one_tls_identity_and_bounded_distinct_endpoints(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            folder=Path(tmp);folder.chmod(0o700);file=folder/'config.json';env={'CHENGLU_INGRESS_CONFIG':str(file)}
            cfg=dict(directory=tmp,server='entry.example.test',port=443,tls=True,sni='ingress.example.test',expectedIPv4='8.8.4.4',entries=[{'server':'entry2.example.test','port':8443}])
            file.write_text(json.dumps(cfg));file.chmod(0o600);self.assertEqual(ingress.configuration(env),cfg)
            variants=[{'tls':False},{'sni':None},{'sni':'127.0.0.1'},{'entries':[]},{'entries':cfg['entries']*5},
                      {'entries':[{'server':cfg['server'],'port':443}]},{'entries':[{'server':'ENTRY2.example.test','port':8443},*cfg['entries']]},
                      {'entries':[dict(cfg['entries'][0],password='not-allowed')]},{'entries':[dict(cfg['entries'][0],port=True)]},
                      {'entries':[dict(cfg['entries'][0],port=0)]},{'entries':[dict(cfg['entries'][0],server='entry2.example.test.')]},
                      {'unknown':True}]
            for change in variants:
                file.write_text(json.dumps(dict(cfg,**change)))
                with self.subTest(change=change),self.assertRaises(OpsError):ingress.configuration(env)
            missing=dict(cfg);del missing['sni'];file.write_text(json.dumps(missing))
            with self.assertRaises(OpsError):ingress.configuration(env)

if __name__=='__main__':unittest.main()
