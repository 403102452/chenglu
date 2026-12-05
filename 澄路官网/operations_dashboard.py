"""Read-only operating totals. Cash receipts, wallet movements and orders are distinct."""
import time


def summary(c):
    stamp=int(time.time())
    def total(sql,args=()):return c.execute(sql,args).fetchone()[0] or 0
    credited=total("SELECT SUM(delta) FROM wallet_ledger WHERE kind='topup'")
    direct=total("SELECT SUM(o.amount_cents) FROM orders o WHERE EXISTS(SELECT 1 FROM money_receipts r WHERE r.kind='order' AND r.target=o.id)")
    wallet_spend=-total("SELECT SUM(delta) FROM wallet_ledger WHERE kind='purchase'")
    wallet_returns=total("SELECT SUM(delta) FROM wallet_ledger WHERE kind IN ('order_refund','component_refund')")
    cash_withdrawals=total("SELECT SUM(amount_cents) FROM withdrawals WHERE status='refunded'")
    direct_refunds=total("""SELECT SUM(o.amount_cents-COALESCE((SELECT SUM(f.amount_cents) FROM component_refunds f WHERE f.order_id=o.id AND f.state='completed'),0))
       FROM orders o WHERE EXISTS(SELECT 1 FROM money_receipts r WHERE r.kind='order_refund' AND r.target=o.id)""")
    component_refunds=total("SELECT SUM(f.amount_cents) FROM component_refunds f WHERE f.state='completed' AND EXISTS(SELECT 1 FROM money_receipts r WHERE r.kind='component_refund' AND r.target=f.id)")
    available=total('SELECT SUM(delta) FROM wallet_ledger')
    held=total("SELECT SUM(amount_cents) FROM withdrawals WHERE status='pending'")
    accounts={r[0]:r[1] for r in c.execute('SELECT status,COUNT(*) FROM account_inventory GROUP BY status')}
    tasks={r[0]:r[1] for r in c.execute("SELECT CASE WHEN status='running' AND lease_until<? THEN 'needs_action' ELSE status END,COUNT(*) FROM supply_tasks GROUP BY 1",(stamp,))}
    orders={r[0]:r[1] for r in c.execute('SELECT status,COUNT(*) FROM orders GROUP BY status')}
    return {'checked_at':stamp,'currency':'CNY','period':'all_time',
      'funds':{'external_received_cents':credited+direct,'topup_credited_cents':credited,'direct_order_received_cents':direct,
               'external_refunded_cents':cash_withdrawals+direct_refunds+component_refunds,
               'wallet_purchase_cents':wallet_spend,'wallet_order_refunded_cents':wallet_returns,
               'available_wallet_cents':available,'held_withdrawal_cents':held,'customer_liability_cents':available+held},
      'accounts':accounts,'supply_tasks':tasks,'orders':orders,
      'valid_inventory':total("SELECT COUNT(*) FROM account_inventory WHERE status='ready' AND expires_at>?",(stamp,)),
      'online_workers':total('SELECT COUNT(*) FROM supply_workers WHERE last_seen>?',(stamp-90,)),
      'pending_topups':total("SELECT COUNT(*) FROM topups WHERE status='pending'"),
      'pending_withdrawals':total("SELECT COUNT(*) FROM withdrawals WHERE status='pending'"),
      'open_tickets':total("SELECT COUNT(*) FROM tickets WHERE status!='closed'"),
      'cash_basis':'外部收款按已核实充值和直接订单收款记录汇总；余额消费和退回余额不重复计算。金额为累计记录，并非支付账户实时余额或利润。'}
