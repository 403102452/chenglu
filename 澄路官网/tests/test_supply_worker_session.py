"""Real local HTTP session lifecycle; no external browser, signup or mail."""
import contextlib,sys,unittest
from pathlib import Path
from unittest.mock import patch,Mock
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import supply_worker as worker
import test_workflow as base
app=base.app

class StopPolling(Exception):pass

class WorkerSession(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    def setUp(self):
        with app.connect() as c:c.execute('DELETE FROM rate_limits')
        secret=app.DATA/'worker-password';secret.write_text('Test-admin-93751');secret.chmod(0o600)
        self.settings={'portal':{'base_url':self.base,'email':'admin@example.test','password_file':str(secret)}}
        self.root=app.DATA/'journals';self.root.mkdir(exist_ok=True)
    def login_count(self):
        with app.connect() as c:return c.execute("SELECT COUNT(*) FROM audit WHERE action='login'").fetchone()[0]
    def test_many_idle_polls_use_one_authenticated_session(self):
        before=self.login_count();rounds=[]
        def sleep(seconds):
            self.assertEqual(seconds,15);rounds.append(seconds)
            if len(rounds)==20:raise StopPolling()
        with patch.object(worker.time,'sleep',side_effect=sleep),patch.object(worker,'execute') as execute:
            with self.assertRaises(StopPolling):worker.consume(self.settings,self.root,'session-test',1,True,contextlib.nullcontext)
            execute.assert_not_called()
        self.assertEqual(self.login_count()-before,1)
        with app.connect() as c:self.assertIsNotNone(c.execute("SELECT last_seen FROM supply_workers WHERE id='session-test'").fetchone())
    def test_expired_session_reauthenticates_then_resumes_polling(self):
        before=self.login_count();rounds=[]
        def sleep(seconds):
            rounds.append(seconds)
            if len(rounds)==1:
                with app.connect() as c:c.execute('DELETE FROM sessions')
            if len(rounds)==3:raise StopPolling()
        with patch.object(worker.time,'sleep',side_effect=sleep):
            with self.assertRaises(StopPolling):worker.consume(self.settings,self.root,'renew-test',1,True,contextlib.nullcontext)
        self.assertEqual(self.login_count()-before,2)
    def test_retryable_completion_recovers_journal_without_reexecuting(self):
        task={'id':'STsessionfixture','kind':'health','job':{}}
        portal=Mock();portal.post.side_effect=[{'task':task},{'task':None}]
        portal.complete.side_effect=[worker.RetryableError('temporary'),{'ok':True}]
        sleeps=[]
        def sleep(seconds):
            sleeps.append(seconds)
            if len(sleeps)==2:raise StopPolling()
        with patch.object(worker,'Portal',return_value=portal) as constructor,patch.object(worker,'execute',return_value={'outcome':'unknown'}) as execute,patch.object(worker.time,'sleep',side_effect=sleep):
            with self.assertRaises(StopPolling):worker.consume({},self.root,'retry-test',1,True,contextlib.nullcontext)
        constructor.assert_called_once();execute.assert_called_once();self.assertEqual(portal.complete.call_count,2)
        self.assertEqual(sleeps,[60,15]);self.assertTrue(worker.read_journal(self.root/'STsessionfixture.json')['submitted'])
        portal.close.assert_called_once()

if __name__=='__main__':unittest.main()
