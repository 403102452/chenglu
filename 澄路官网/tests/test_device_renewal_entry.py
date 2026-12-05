"""Device ticket renewal context and current entitlement gates, local DB/HTTP only."""
import uuid,unittest,time
import test_client_authority as authority
import test_workflow as workflow
app=authority.app

class DeviceRenewalEntry(unittest.TestCase):
    setUpClass=classmethod(authority.ClientAuthority.setUpClass.__func__)
    tearDownClass=classmethod(authority.ClientAuthority.tearDownClass.__func__)
    setUp=authority.ClientAuthority.setUp
    tearDown=authority.ClientAuthority.tearDown
    paid=authority.ClientAuthority.paid
    activate=authority.ClientAuthority.activate
    call_device=authority.ClientAuthority.call_device

    def fixture(self):
        order,license=self.paid();_,device=self.activate(license)
        # Synthetic fulfilled source; no vendor provisioning or real payment.
        with app.connect() as c:c.execute("UPDATE orders SET status='delivered' WHERE id=?",(order,))
        return order,license,device

    def ticket(self,device,target='renew',**extra):
        code,r=self.call_device(device,'web-login',dict(target=target,**extra));self.assertEqual(code,200,r)
        return r['data']['url'].split('#ticket=')[1]

    def consume(self,token):
        client=workflow.Client(self.base)
        return client,client.call('/api/client/web-login/consume',{'ticket':token})

    def test_renew_ticket_uses_bound_order_not_client_supplied_context(self):
        order,_,device=self.fixture();other,_,_=self.fixture()
        token=self.ticket(device,orderId=other,redirect='https://example.invalid/')
        client,(code,r)=self.consume(token);self.assertEqual(code,200,r)
        self.assertEqual(r['data']['target'],'/account.html?view=orders&renew=1&order='+order)
        self.assertEqual(client.call('/api/me')[1]['user']['email'],'customer@example.test')
        self.assertEqual(client.call('/api/client/web-login/consume',{'ticket':token})[0],403)

    def test_other_ticket_destinations_keep_existing_contract(self):
        _,_,device=self.fixture()
        for target in ('orders','tickets'):
            _,(code,r)=self.consume(self.ticket(device,target));self.assertEqual(code,200,r)
            self.assertEqual(r['data']['target'],'/account.html?view='+target)
        self.assertEqual(self.call_device(device,'web-login',{'target':'https://example.invalid/'})[0],400)

    def test_revocation_between_issue_and_consume_never_creates_session(self):
        for mode in ('device','license','order','user'):
            order,license,device=self.fixture();token=self.ticket(device)
            with app.connect() as c:
                if mode=='device':c.execute('UPDATE client_devices SET revoked=1 WHERE id=?',(device['deviceId'],))
                elif mode=='license':c.execute('UPDATE client_licenses SET expires=? WHERE id=?',(int(time.time())-1,license['id']))
                elif mode=='order':c.execute("UPDATE orders SET status='refund_requested' WHERE id=?",(order,))
                else:c.execute('INSERT OR REPLACE INTO client_customer_status SELECT user_id,1 FROM orders WHERE id=?',(order,))
            client,(code,r)=self.consume(token);self.assertEqual(code,403,mode);self.assertIsNone(client.call('/api/me')[1]['user'])
            with app.connect() as c:c.execute('DELETE FROM client_customer_status')

    def test_manual_renewal_checks_current_component_state_at_submit(self):
        order,_,_=self.fixture()
        for state in ('refund_requested','refunded','disabled'):
            with app.connect() as c:c.execute("INSERT OR REPLACE INTO order_components(order_id,kind,amount_cents,state) VALUES(?,'membership',1,?)",(order,state))
            data={'products':['claude'],'renewal_of':order,'request_key':str(uuid.uuid4()),'notes':'synthetic renewal'}
            self.assertEqual(self.customer.call('/api/orders',data)[0],409,state)
        with app.connect() as c:
            self.assertEqual(c.execute('SELECT COUNT(*) FROM orders WHERE renewal_of=?',(order,)).fetchone()[0],0)
            c.execute("UPDATE order_components SET state='active' WHERE order_id=?",(order,))
        self.assertEqual(self.customer.call('/api/orders',dict(data,request_key=str(uuid.uuid4())))[0],200)

    def test_catalog_renewal_also_checks_current_component_state(self):
        order,_,_=self.fixture()
        for kind in ('network','membership'):
            with app.connect() as c:
                c.execute("UPDATE order_components SET state='active' WHERE order_id=?",(order,))
                c.execute("INSERT OR REPLACE INTO order_components(order_id,kind,amount_cents,state) VALUES(?,?,1,'refund_requested')",(order,kind))
            code,r=self.customer.call('/api/checkout',{'sku':'renew-pro-month','renewal_of':order,'request_key':str(uuid.uuid4())})
            self.assertEqual(code,409,r)
            self.assertIn('退款',r['error'])

    def test_foreign_order_cannot_be_submitted_as_manual_renewal(self):
        order,_,_=self.fixture()
        self.assertEqual(self.other.call('/api/orders',{'products':['claude'],'renewal_of':order,'request_key':str(uuid.uuid4())})[0],400)

    def test_catalog_renewal_rechecks_original_package_behind_renewal_order(self):
        order,_,_=self.fixture()
        code,r=self.customer.call('/api/checkout',{'sku':'renew-pro-month','renewal_of':order,'request_key':str(uuid.uuid4())})
        self.assertEqual(code,200,r);renewal=r['id']
        with app.connect() as c:
            c.execute("UPDATE orders SET status='delivered' WHERE id=?",(renewal,))
            c.execute("INSERT OR REPLACE INTO order_components(order_id,kind,amount_cents,state) VALUES(?,'membership',1,'refunded')",(order,))
        code,r=self.customer.call('/api/checkout',{'sku':'renew-pro-month','renewal_of':renewal,'request_key':str(uuid.uuid4())})
        self.assertEqual(code,409,r);self.assertIn('原套餐',r['error'])

if __name__=='__main__':unittest.main()
