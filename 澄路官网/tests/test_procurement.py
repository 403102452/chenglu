import concurrent.futures
import json
import secrets
import sqlite3
import tempfile
import unittest
from pathlib import Path

import test_workflow as base
from scripts import database_admin

app = base.app


class Procurement(unittest.TestCase):
    setUpClass = classmethod(base.Workflow.setUpClass.__func__)
    tearDownClass = classmethod(base.Workflow.tearDownClass.__func__)

    def account(self):
        code, result = self.admin.call('/api/admin/ops/batches', {
            'domain':'qa.example.test','prefix':'cost','count':1,
            'product_id':'claude','request_key':secrets.token_hex(8)})
        self.assertEqual(code, 200, result)
        row = next(a for a in self.admin.call('/api/admin/ops')[1]['accounts'] if a['batch_id']==result['id'])
        return row

    def body(self, **changes):
        value = {'kind':'payment','category':'hosting','supplier':'TEST SUPPLIER',
                 'currency':'CNY','amount_cents':2000,'reference':secrets.token_hex(12),
                 'note':'Synthetic bookkeeping; no external payment',
                 'paid_at':'2026-12-01T10:00:00+08:00','confirmed':True,
                 'request_key':secrets.token_hex(12)}
        value.update(changes)
        return value

    def add(self, data):
        code, result = self.admin.call('/api/admin/procurement', data)
        self.assertEqual(code, 200, result)
        return result['id']

    def refund(self, ident, amount=500):
        return self.body(kind='refund',parent_id=ident,amount_cents=amount,
                         category='',supplier='',currency='',paid_at='2026-12-02T10:00:00+08:00')

    def view(self):
        code, result = self.admin.call('/api/admin/procurement')
        self.assertEqual(code,200,result)
        return result

    def void(self, ident):
        return self.admin.call('/api/admin/procurement/void',{'id':ident,'reason':'Test correction','confirmed':True})

    def test_01_permission_and_client_isolation(self):
        for client in (self.customer,self.other):
            self.assertEqual(client.call('/api/admin/procurement')[0],403)
            self.assertEqual(client.call('/api/admin/procurement',self.body())[0],403)
            self.assertEqual(client.call('/api/admin/procurement/void',{'id':'none'})[0],403)
        row=self.account();self.add(self.body(category='subscription',account_id=row['id'],note='PRIVATE COST DETAIL'))
        for path in ('/api/ops/accounts','/api/ops/wallet','/api/orders'):
            self.assertNotIn('PRIVATE COST DETAIL',json.dumps(self.customer.call(path)[1]))

    def test_02_idempotency_receipt_and_immutable_correction(self):
        body=self.body();ident=self.add(body);self.assertEqual(ident,self.add(body))
        self.assertEqual(self.admin.call('/api/admin/procurement',dict(body,amount_cents=3000))[0],409)
        duplicate=dict(body,request_key=secrets.token_hex(8),supplier='  test supplier  ',reference=body['reference'].upper())
        self.assertEqual(self.admin.call('/api/admin/procurement',duplicate)[0],409)
        self.assertEqual(self.void(ident)[0],200);self.assertEqual(self.void(ident)[0],200)
        self.assertEqual(self.add(body),ident)
        self.assertEqual(self.admin.call('/api/admin/procurement',duplicate)[0],409)
        changed={'id':ident,'reason':'different','confirmed':True}
        self.assertEqual(self.admin.call('/api/admin/procurement/void',changed)[0],409)
        record=next(r for r in self.view()['expenses'] if r['id']==ident)
        self.assertEqual(record['amount_cents'],2000);self.assertEqual(record['void_reason'],'Test correction')

    def test_03_partial_refund_limit_and_wallet_unchanged(self):
        wallet=self.customer.call('/api/ops/wallet')[1];row=self.account()
        ident=self.add(self.body(category='subscription',account_id=row['id'],currency='USD'))
        refund=self.refund(ident,600);rid=self.add(refund);self.assertEqual(self.add(refund),rid)
        self.assertEqual(self.admin.call('/api/admin/procurement',self.refund(ident,1401))[0],409)
        self.assertEqual(self.void(ident)[0],409)
        self.add(self.refund(ident,1400))
        self.assertEqual(self.admin.call('/api/admin/procurement',self.refund(ident,1))[0],409)
        record=next(r for r in self.view()['expenses'] if r['id']==ident)
        self.assertEqual(record['refunded_cents'],2000)
        current=next(a for a in self.admin.call('/api/admin/ops')[1]['accounts'] if a['id']==row['id'])
        self.assertEqual(current['version'],row['version']);self.assertEqual(current['status'],row['status'])
        self.assertEqual(wallet,self.customer.call('/api/ops/wallet')[1])

    def test_04_refund_correction_then_original_void(self):
        ident=self.add(self.body());rid=self.add(self.refund(ident))
        self.assertEqual(self.void(rid)[0],200);self.assertEqual(self.void(ident)[0],200)
        self.assertEqual(self.admin.call('/api/admin/procurement',self.refund(ident))[0],409)
        self.assertEqual(self.admin.call('/api/admin/procurement',self.refund(rid))[0],409)

    def test_05_currency_summary_and_account_allocation(self):
        before={r['currency']:r for r in self.view()['totals']};a=self.account()
        ident=self.add(self.body(category='subscription',account_id=a['id'],currency='EUR',amount_cents=2025))
        self.add(self.refund(ident,25))
        self.add(self.body(category='mailbox',batch_id=a['batch_id'],currency='HKD',amount_cents=777))
        data=self.view();after={r['currency']:r for r in data['totals']}
        self.assertEqual(after['EUR']['net_cents']-before.get('EUR',{}).get('net_cents',0),2000)
        self.assertEqual(after['HKD']['net_cents']-before.get('HKD',{}).get('net_cents',0),777)
        self.assertEqual(next(r for r in data['account_costs'] if r['account_id']==a['id']),
                         {'account_id':a['id'],'currency':'EUR','net_cents':2000})

    def test_06_input_and_target_validation(self):
        for changes in ({'confirmed':False},{'amount_cents':True},{'amount_cents':0},
                        {'amount_cents':1.2},{'currency':'JPY'},{'kind':'adjust'},
                        {'paid_at':'2026-01-01T10:00:00'},{'paid_at':'2099-01-01T00:00:00Z'},
                        {'supplier':''},{'category':'subscription'}, {'category':'unknown'},
                        {'reference':''},{'parent_id':'unknown'}):
            with self.subTest(changes=changes):
                self.assertEqual(self.admin.call('/api/admin/procurement',self.body(**changes))[0],400)
        self.assertEqual(self.admin.call('/api/admin/procurement',self.body(account_id='absent'))[0],404)
        self.assertEqual(self.admin.call('/api/admin/procurement',self.body(batch_id='absent'))[0],404)
        a=self.account()
        self.assertEqual(self.admin.call('/api/admin/procurement',self.body(account_id=a['id'],batch_id=a['batch_id']))[0],400)
        ident=self.add(self.body(currency='USD'))
        for changes in ({'currency':'CNY'},{'supplier':'WRONG'},{'paid_at':'2026-11-01T00:00:00Z'}):
            self.assertEqual(self.admin.call('/api/admin/procurement',dict(self.refund(ident),**changes))[0],400)

    def test_07_concurrent_refunds_do_not_overdraw(self):
        ident=self.add(self.body(amount_cents=1000))
        clients=[]
        for _ in range(2):
            client=base.Client(self.base)
            self.assertEqual(client.call('/api/login',{'email':'admin@example.test','password':'Test-admin-93751'})[0],200)
            clients.append(client)
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            responses=list(pool.map(lambda client:client.call('/api/admin/procurement',self.refund(ident,600)),clients))
        self.assertEqual(sorted(r[0] for r in responses),[200,409])
        self.assertEqual(next(r for r in self.view()['expenses'] if r['id']==ident)['refunded_cents'],600)

    def test_08_backup_restore_preserves_procurement(self):
        ident=self.add(self.body());self.void(ident)
        with tempfile.TemporaryDirectory() as temp:
            backup=Path(temp)/'backup.sqlite3'
            saved=database_admin.backup_database(app.DB,backup)
            self.assertGreater(saved['counts']['supplier_expenses'],0)
            self.assertGreater(saved['counts']['supplier_expense_voids'],0)
            result=database_admin.restore_database(backup,Path(temp)/'restored')
            self.assertTrue(result['business_records_verified'])
            with database_admin.readonly(Path(temp)/'restored/chenglu.sqlite3') as c:
                actual=database_admin.inspect(c)
            for name in ('supplier_expenses','supplier_expense_voids'):
                self.assertEqual(saved['digests'][name],actual['digests'][name])

    def test_09_older_backup_without_new_tables_remains_readable(self):
        with tempfile.TemporaryDirectory() as temp:
            old=Path(temp)/'older.sqlite3'
            with app.connect() as source,sqlite3.connect(old) as target:source.backup(target)
            with sqlite3.connect(old) as c:
                c.execute('DROP TABLE supplier_expense_voids');c.execute('DROP TABLE supplier_expenses')
            backup=Path(temp)/'backup.sqlite3'
            saved=database_admin.backup_database(old,backup)
            self.assertNotIn('supplier_expenses',saved['counts'])
            self.assertTrue(database_admin.restore_database(backup,Path(temp)/'restored')['business_records_verified'])

    def test_10_full_history_and_totals_beyond_first_page(self):
        body=self.body(supplier='PAGE TEST',amount_cents=1,currency='GBP')
        first=self.add(body)
        # Seed bulk historical records to exercise actual HTTP pagination without
        # spending 201 HTTP roundtrips on already-covered record validation.
        with app.connect() as c:
            for index in range(205):
                c.execute('''INSERT INTO supplier_expenses SELECT ?,kind,parent_id,category,supplier,currency,
                  amount_cents,account_id,batch_id,?,?,paid_at,note,actor_id,created_at,?,payload_hash
                  FROM supplier_expenses WHERE id=?''',
                  ('PAGE'+str(index),'PAGE-REF-'+str(index),'PAGE-KEY-'+str(index),'PAGE-REQUEST-'+str(index),first))
        latest=self.view();self.assertEqual(len(latest['expenses']),200)
        code,older=self.admin.call('/api/admin/procurement/history/'+str(latest['next_cursor']))
        self.assertEqual(code,200,older);self.assertTrue(any(r['id']==first for r in older['expenses']))
        self.assertFalse({r['id'] for r in latest['expenses']} & {r['id'] for r in older['expenses']})
        self.assertEqual(latest['totals'],older['totals'])
        self.assertEqual(next(r for r in latest['totals'] if r['currency']=='GBP')['net_cents'],206)
        self.assertIsNone(older['next_cursor'])
        self.assertEqual(self.admin.call('/api/admin/procurement/history/0')[0],400)
        self.assertEqual(self.customer.call('/api/admin/procurement/history/1')[0],403)
        self.add(self.refund(first,1))


if __name__=='__main__':unittest.main(verbosity=2)
