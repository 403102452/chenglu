"""Operator-recorded supplier payments. Never moves money or changes entitlements."""
import datetime
import hashlib
import json
import re

from operations import OpsError, amount, now, txt, uid

CURRENCIES = ('CNY', 'USD', 'EUR', 'GBP', 'HKD')
CATEGORIES = ('subscription', 'mailbox', 'hosting', 'other')


def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS supplier_expenses(
      id TEXT PRIMARY KEY, kind TEXT NOT NULL CHECK(kind IN ('payment','refund')),
      parent_id TEXT REFERENCES supplier_expenses(id),
      category TEXT NOT NULL, supplier TEXT NOT NULL, currency TEXT NOT NULL,
      amount_cents INTEGER NOT NULL CHECK(amount_cents>0),
      account_id TEXT REFERENCES account_inventory(id), batch_id TEXT REFERENCES mailbox_batches(id),
      reference TEXT NOT NULL, receipt_key TEXT UNIQUE NOT NULL, paid_at INTEGER NOT NULL,
      note TEXT NOT NULL, actor_id TEXT NOT NULL REFERENCES users(id), created_at INTEGER NOT NULL,
      request_key TEXT NOT NULL, payload_hash TEXT NOT NULL, UNIQUE(actor_id,request_key));
    CREATE TABLE IF NOT EXISTS supplier_expense_voids(
      expense_id TEXT PRIMARY KEY REFERENCES supplier_expenses(id), reason TEXT NOT NULL,
      actor_id TEXT NOT NULL REFERENCES users(id), created_at INTEGER NOT NULL);
    CREATE INDEX IF NOT EXISTS supplier_expense_parent ON supplier_expenses(parent_id);
    CREATE INDEX IF NOT EXISTS supplier_expense_account ON supplier_expenses(account_id);
    ''')


def require_admin(user):
    if user['role'] != 'admin':
        raise OpsError('需要管理员权限', 403)


def paid_time(value):
    try:
        stamp = datetime.datetime.fromisoformat(value.replace('Z', '+00:00'))
        if stamp.tzinfo is None or stamp.utcoffset() is None:
            raise ValueError()
        timestamp = int(stamp.timestamp())
        if not 0 < timestamp <= now():
            raise ValueError()
        return timestamp
    except (ValueError, OverflowError):
        raise OpsError('实际付款 / 退款时间须包含时区，且不能晚于当前时间')


def refunded(c, ident):
    return c.execute('''SELECT COALESCE(SUM(e.amount_cents),0) FROM supplier_expenses e
      LEFT JOIN supplier_expense_voids v ON v.expense_id=e.id
      WHERE e.parent_id=? AND v.expense_id IS NULL''', (ident,)).fetchone()[0]


def listing(c, user, before=None):
    require_admin(user)
    if before is not None and (type(before) is not int or not 0 < before < 2**63):
        raise OpsError('采购记录分页参数无效')
    totals = [dict(r) for r in c.execute('''SELECT currency,
      SUM(CASE WHEN kind='payment' THEN amount_cents ELSE 0 END) AS paid_cents,
      SUM(CASE WHEN kind='refund' THEN amount_cents ELSE 0 END) AS refunded_cents,
      SUM(CASE WHEN kind='payment' THEN amount_cents ELSE -amount_cents END) AS net_cents
      FROM supplier_expenses e LEFT JOIN supplier_expense_voids v ON v.expense_id=e.id
      WHERE v.expense_id IS NULL GROUP BY currency ORDER BY currency''')]
    rows = [dict(r) for r in c.execute('''SELECT e.*,e.rowid AS cursor,a.email,v.reason AS void_reason,
      v.created_at AS voided_at FROM supplier_expenses e
      LEFT JOIN account_inventory a ON a.id=e.account_id
      LEFT JOIN supplier_expense_voids v ON v.expense_id=e.id
      WHERE (? IS NULL OR e.rowid < ?) ORDER BY e.rowid DESC LIMIT 201''', (before,before))]
    has_more=len(rows)>200
    rows=rows[:200]
    for row in rows:
        for key in ('receipt_key', 'payload_hash', 'request_key'):
            row.pop(key)
        row['refunded_cents'] = refunded(c, row['id']) if row['kind'] == 'payment' else 0
    by_account = [dict(r) for r in c.execute('''SELECT account_id,currency,
      SUM(CASE WHEN kind='payment' THEN amount_cents ELSE -amount_cents END) AS net_cents
      FROM supplier_expenses e LEFT JOIN supplier_expense_voids v ON v.expense_id=e.id
      WHERE v.expense_id IS NULL AND account_id IS NOT NULL GROUP BY account_id,currency''')]
    missing = c.execute('''SELECT COUNT(*) FROM account_inventory a
      WHERE a.status IN ('ready','assigned') AND NOT EXISTS(
        SELECT 1 FROM supplier_expenses e LEFT JOIN supplier_expense_voids v ON v.expense_id=e.id
        WHERE e.account_id=a.id AND e.kind='payment' AND e.category='subscription' AND v.expense_id IS NULL)''').fetchone()[0]
    return {'expenses': rows, 'totals': totals, 'account_costs': by_account,
            'count': c.execute('SELECT COUNT(*) FROM supplier_expenses').fetchone()[0],
            'next_cursor': rows[-1]['cursor'] if has_more else None,
            'accounts_without_cost': missing}


def record(c, user, data, handler):
    require_admin(user)
    if data.get('confirmed') is not True:
        raise OpsError('请确认已核对实际付款或退款，本操作仅记账')
    # Canonicalize before checking idempotency so a retried refund remains safe even
    # when its earlier successful response was lost or the original was later voided.
    payload = {key: txt(data, key, limit, required) for key, limit, required in (
        ('kind', 10, True), ('category', 30, False), ('supplier', 120, False),
        ('currency', 3, False), ('account_id', 40, False), ('batch_id', 40, False),
        ('parent_id', 40, False), ('reference', 200, True), ('note', 1000, True))}
    payload['amount_cents'] = amount(data)
    payload['paid_at'] = paid_time(txt(data, 'paid_at', 40))
    key = txt(data, 'request_key', 80)
    signature = hashlib.sha256(json.dumps(payload, sort_keys=True).encode()).hexdigest()
    old = c.execute('SELECT id,payload_hash FROM supplier_expenses WHERE actor_id=? AND request_key=?', (user['id'], key)).fetchone()
    if old:
        if old['payload_hash'] != signature:
            raise OpsError('同一次请求的内容发生变化，请核对已保存记录', 409)
        return {'id': old['id']}
    p = dict(payload)
    if p['kind'] == 'refund':
        original = c.execute('''SELECT e.* FROM supplier_expenses e
          LEFT JOIN supplier_expense_voids v ON v.expense_id=e.id
          WHERE e.id=? AND e.kind='payment' AND v.expense_id IS NULL''', (p['parent_id'],)).fetchone()
        if not original:
            raise OpsError('原采购支出不存在或已作废', 409)
        if p['amount_cents'] + refunded(c, original['id']) > original['amount_cents']:
            raise OpsError('累计供应商退款不能超过原支出金额', 409)
        if p['paid_at'] < original['paid_at']:
            raise OpsError('退款时间不能早于原付款时间')
        for field in ('category', 'supplier', 'currency', 'account_id', 'batch_id'):
            if p[field] and p[field] != original[field]:
                raise OpsError('退款须沿用原支出的币种、供应商与关联范围')
            p[field] = original[field]
    elif p['kind'] == 'payment':
        if p['parent_id'] or p['category'] not in CATEGORIES or p['currency'] not in CURRENCIES or not p['supplier']:
            raise OpsError('请检查支出类别、供应商和币种')
        if p['account_id'] and p['batch_id']:
            raise OpsError('账号和批次只能关联一项，避免重复分摊')
        if p['category'] == 'subscription' and not p['account_id']:
            raise OpsError('会员支出需要关联实际账号')
        if p['account_id'] and not c.execute('SELECT 1 FROM account_inventory WHERE id=?', (p['account_id'],)).fetchone():
            raise OpsError('关联账号不存在', 404)
        if p['batch_id'] and not c.execute('SELECT 1 FROM mailbox_batches WHERE id=?', (p['batch_id'],)).fetchone():
            raise OpsError('关联邮箱批次不存在', 404)
    else:
        raise OpsError('不支持的记账类型')
    receipt_key = hashlib.sha256(json.dumps([re.sub(r'\s+', ' ', p['supplier']).casefold(),
                                          p['reference'].casefold()], ensure_ascii=False).encode()).hexdigest()
    if c.execute('SELECT 1 FROM supplier_expenses WHERE receipt_key=?', (receipt_key,)).fetchone():
        raise OpsError('该供应商流水已有记录（含作废记录），请核对；更正记录可附更正序号', 409)
    ident = uid('SP')
    c.execute('''INSERT INTO supplier_expenses
      (id,kind,parent_id,category,supplier,currency,amount_cents,account_id,batch_id,reference,
       receipt_key,paid_at,note,actor_id,created_at,request_key,payload_hash)
      VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)''',
      (ident, p['kind'], p['parent_id'] or None, p['category'], p['supplier'], p['currency'],
       p['amount_cents'], p['account_id'] or None, p['batch_id'] or None, p['reference'],
       receipt_key, p['paid_at'], p['note'], user['id'], now(), key, signature))
    handler.event_audit(c, user, 'supplier_' + p['kind'] + '_recorded', ident)
    return {'id': ident}


def void(c, user, data, handler):
    require_admin(user)
    if data.get('confirmed') is not True:
        raise OpsError('请确认这是记账纠错；实际退费请登记供应商退款')
    ident = txt(data, 'id', 40)
    reason = txt(data, 'reason', 1000)
    row = c.execute('SELECT * FROM supplier_expenses WHERE id=?', (ident,)).fetchone()
    if not row:
        raise OpsError('支出记录不存在', 404)
    old = c.execute('SELECT reason FROM supplier_expense_voids WHERE expense_id=?', (ident,)).fetchone()
    if old:
        if old['reason'] != reason:
            raise OpsError('记录已作废，不能修改历史原因', 409)
        return {'ok': True}
    if row['kind'] == 'payment' and refunded(c, ident):
        raise OpsError('先核对该支出下的供应商退款记录，不能直接作废原支出', 409)
    c.execute('INSERT INTO supplier_expense_voids VALUES(?,?,?,?)', (ident, reason, user['id'], now()))
    handler.event_audit(c, user, 'supplier_record_voided', ident)
    return {'ok': True}
