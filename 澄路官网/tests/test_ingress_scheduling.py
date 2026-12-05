"""Isolated scheduler: private SQLite, bounded fake RPC barriers, no host network."""
import json,sqlite3,tempfile,threading,time,unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import ingress_authority as ingress
from operations import OpsError

class Scheduling(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.path=Path(self.tmp.name)/'scheduler.sqlite'
        with self.connect() as c:
            c.execute('CREATE TABLE ingress_jobs(id TEXT PRIMARY KEY,cancelled INTEGER,state TEXT,receipt TEXT,checked INTEGER,created INTEGER,updated INTEGER)')
            c.executemany('INSERT INTO ingress_jobs VALUES(?,0,?,?,1,?,0)',[(f'job-{i}','active',json.dumps({'expires':1000+i}),i) for i in range(14)])
        self.worker=ingress.Worker(self.connect,self.tmp.name,{})
        self.worker.desired=lambda c,r:(None,None,not r['cancelled'])
    def connect(self):
        c=sqlite3.connect(self.path,timeout=5);c.row_factory=sqlite3.Row;return c
    def test_priority_concurrency_and_no_overlapping_cycle(self):
        gate=threading.Event();entered=threading.Event();lock=threading.Lock();order=[];active=0;maximum=0
        with self.connect() as c:c.execute("UPDATE ingress_jobs SET receipt=NULL WHERE id='job-0'")
        def sync(ident):
            nonlocal active,maximum
            with lock:
                active+=1;maximum=max(maximum,active);order.append(ident)
                if active==6:entered.set()
            if not gate.wait(5):raise AssertionError('fixture gate timeout')
            with lock:active-=1
        self.worker._sync=sync
        with ThreadPoolExecutor(max_workers=1) as pool:
            cycle=pool.submit(self.worker.run_once)
            try:
                self.assertTrue(entered.wait(3));self.worker.run_once();self.assertEqual(len(order),6)
                with self.connect() as c:c.execute("UPDATE ingress_jobs SET cancelled=1 WHERE id='job-13'")
            finally:gate.set()
            cycle.result(timeout=5)
        self.assertEqual(maximum,6);self.assertEqual(order[6],'job-13');self.assertEqual(order[-1],'job-0');self.assertEqual(len(set(order)),14)
    def test_outage_stops_dispatch_after_first_wave_and_does_not_leak_errors(self):
        calls=[]
        def sync(ident):calls.append(ident);raise ingress.ControlError(503)
        self.worker._sync=sync;self.worker.run_once();self.assertLessEqual(len(calls),6)
        with self.connect() as c:
            for ident in calls:
                row=c.execute('SELECT * FROM ingress_jobs WHERE id=?',(ident,)).fetchone()
                self.assertIsNone(row['receipt']);self.assertIsNone(row['checked']);self.assertEqual(row['state'],'pending')
        self.worker._sync=lambda ident:calls.append(ident)
        calls.clear();self.worker.run_once();self.assertEqual(len(calls),14)
    def test_one_bad_user_does_not_starve_other_renewals(self):
        done=[]
        def sync(ident):
            if ident=='job-0':raise OpsError('private-fixture-invalid-receipt',409)
            done.append(ident)
        self.worker._sync=sync;self.worker.run_once();self.assertEqual(len(done),13)
        with self.connect() as c:self.assertNotIn('private-fixture',str([tuple(r) for r in c.execute('SELECT * FROM ingress_jobs')]))
    def test_same_user_serialized_across_direct_calls_and_connection_closed(self):
        lock=threading.Lock();active=0;maximum=0
        def sync(ident):
            nonlocal active,maximum
            with lock:active+=1;maximum=max(maximum,active)
            time.sleep(.02)
            with lock:active-=1
        self.worker._sync=sync
        with ThreadPoolExecutor(max_workers=6) as pool:list(pool.map(self.worker.sync,['job-0']*6))
        self.assertEqual(maximum,1)
        with self.worker.connect() as c:c.execute('SELECT 1')
        with self.assertRaises(sqlite3.ProgrammingError):c.execute('SELECT 1')

if __name__=='__main__':unittest.main()
