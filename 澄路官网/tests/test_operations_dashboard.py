"""Funds are counted by settlement evidence, never by displayed order totals."""
import time,unittest
import test_workflow as base
import test_operations as ops
app=base.app

class Dashboard(unittest.TestCase):
    setUpClass=classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass=classmethod(base.Workflow.tearDownClass.__func__)
    fund=ops.ExtendedWorkflow.fund
    wallet_balance=ops.ExtendedWorkflow.wallet_balance
    batch=ops.ExtendedWorkflow.batch
    create=base.Workflow.create
    order=base.Workflow.order
    action=base.Workflow.action
    quoted=base.Workflow.quoted
    paid=base.Workflow.paid
    def snapshot(self):
        code,result=self.admin.call('/api/admin/dashboard');self.assertEqual(code,200,result);return result
    def test_cash_wallet_and_refunds_do_not_double_count(self):
        initial=self.snapshot()['funds'];self.fund('DASH-CASH',50000)
        order=self.quoted();order=self.action(self.customer,order,'accept_quote');order=self.action(self.customer,order,'wallet_pay')
        f=self.snapshot()['funds'];self.assertEqual(f['external_received_cents']-initial['external_received_cents'],50000);self.assertEqual(f['wallet_purchase_cents']-initial['wallet_purchase_cents'],19900);self.assertEqual(f['customer_liability_cents']-initial['customer_liability_cents'],30100)
        order=self.action(self.customer,order,'request_refund',reason='隔离资金统计验收');order=self.action(self.admin,order,'refund')
        f=self.snapshot()['funds'];self.assertEqual(f['external_refunded_cents'],initial['external_refunded_cents']);self.assertEqual(f['wallet_order_refunded_cents']-initial['wallet_order_refunded_cents'],19900)
        code,w=self.customer.call('/api/ops/withdrawals',{'amount_cents':1000,'note':'隔离现金退款'});self.assertEqual(code,200,w)
        f=self.snapshot()['funds'];self.assertEqual(f['customer_liability_cents']-initial['customer_liability_cents'],50000);self.assertEqual(f['held_withdrawal_cents']-initial['held_withdrawal_cents'],1000)
        self.assertEqual(self.admin.call('/api/admin/ops/withdrawal',{'id':w['id'],'action':'complete','note':'仅模拟实际转账','receipt':'DASH-WITHDRAW'})[0],200)
        direct=self.paid();self.assertEqual(self.snapshot()['funds']['external_received_cents']-initial['external_received_cents'],69900)
        # Fixture a completed external partial refund, then perform the remaining full refund through HTTP.
        with app.connect() as c:
            c.execute("INSERT INTO component_refunds(id,order_id,kind,state,reason,amount_cents,reference,created,updated) VALUES(?,?,?,'completed',?,4000,?,?,?)",('DASH-COMP',direct['id'],'membership','isolated partial refund','DASH-PARTIAL',app.now(),app.now()))
            app.operations.receipt(c,'DASH-PARTIAL','component_refund','DASH-COMP')
        self.assertEqual(self.snapshot()['funds']['external_refunded_cents']-initial['external_refunded_cents'],5000)
        direct=self.action(self.customer,direct,'request_refund',reason='剩余金额退款');direct=self.action(self.admin,direct,'refund',refund_reference='DASH-FULL')
        f=self.snapshot()['funds'];self.assertEqual(f['external_refunded_cents']-initial['external_refunded_cents'],20900);self.assertEqual(f['external_received_cents']-initial['external_received_cents'],69900)
    def test_permissions(self):
        self.assertEqual(base.Client(self.base).call('/api/admin/dashboard')[0],401)
        self.assertEqual(self.customer.call('/api/admin/dashboard')[0],403)
    def test_queue_counts_are_complete_and_expired_leases_need_action(self):
        _,accounts=self.batch('dashboard-queue');account=accounts[0];stamp=int(time.time())
        with app.connect() as c:
            c.executemany('INSERT INTO supply_tasks(id,account_id,kind,status,account_version,created_at,updated_at) VALUES(?,?,?, ?,1,?,?)',[(f'DASH-{i}',account['id'],'register','queued',stamp,stamp) for i in range(201)])
            c.execute("INSERT INTO supply_tasks(id,account_id,kind,status,account_version,lease_until,created_at,updated_at) VALUES('DASH-STALE',?,'register','running',1,?,?,?)",(account['id'],stamp-1,stamp,stamp))
            c.execute("INSERT INTO supply_workers VALUES('DASH-WORKER',?)",(stamp,))
        data=self.snapshot();self.assertEqual(data['supply_tasks']['queued'],201);self.assertEqual(data['supply_tasks']['needs_action'],1);self.assertEqual(data['online_workers'],1)
        with app.connect() as c:self.assertEqual(c.execute("SELECT status FROM supply_tasks WHERE id='DASH-STALE'").fetchone()[0],'running')

if __name__=='__main__':unittest.main()
