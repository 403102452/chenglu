"""Incident-time refund quotes; evidence is reviewed by a human, never inferred from IPQS."""
import base64
import json
import os
import time
import uuid
from operations import OpsError, txt

POLICY = 'claude-prorata-v1'


def initialize(c):
    c.executescript('''
    CREATE TABLE IF NOT EXISTS claude_refund_claims(
      id TEXT PRIMARY KEY,order_id TEXT NOT NULL REFERENCES orders(id),
      account_id TEXT NOT NULL REFERENCES account_inventory(id),
      receipt_id TEXT NOT NULL REFERENCES client_reputation_receipts(id),
      basis TEXT NOT NULL,policy TEXT NOT NULL,occurred_at INTEGER NOT NULL,
      term_start INTEGER NOT NULL,term_end INTEGER NOT NULL,paid_cents INTEGER NOT NULL,
      quoted_cents INTEGER NOT NULL,state TEXT NOT NULL,component_refund_id TEXT,
      reason TEXT NOT NULL,review_note TEXT NOT NULL DEFAULT '',created_at INTEGER NOT NULL,
      reviewed_at INTEGER,reviewer_id TEXT REFERENCES users(id));
    CREATE UNIQUE INDEX IF NOT EXISTS claude_refund_active_order
      ON claude_refund_claims(order_id) WHERE state!='rejected';
    ''')
    columns={r[1] for r in c.execute('PRAGMA table_info(claude_refund_claims)')}
    if 'coverage_id' not in columns:c.execute('ALTER TABLE claude_refund_claims ADD COLUMN coverage_id TEXT')
    if 'coverage_evidence' not in columns:c.execute("ALTER TABLE claude_refund_claims ADD COLUMN coverage_evidence TEXT NOT NULL DEFAULT '{}'")


def basis():
    # No monetary-policy default: the operator must explicitly select the basis.
    value = os.environ.get('CHENGLU_CLAUDE_REFUND_BASIS', '')
    if value not in ('membership', 'order'):
        raise OpsError('封号按期退款的计算基数尚未配置，请通过工单申请人工核对', 503)
    return value


def prorate(paid, start, end, occurred):
    if any(type(v) is not int for v in (paid, start, end, occurred)) or not 0 <= paid <= 100000000 or not 0 <= start <= occurred < end <= 253402300799:
        raise OpsError('需要有效的成交金额、服务期限和期限内的封号时间')
    return paid * (end - occurred) // (end - start)


def incident(data):
    stamp = data.get('occurred_at')
    now = int(time.time())
    if type(stamp) is not int or not now-30*86400 <= stamp <= now:
        raise OpsError('封号时间须为最近 30 天内已经发生的时间')
    return stamp


def live_order(c, order):
    import service_lifecycle as lifecycle
    if order['status'] not in lifecycle.PAID:
        raise OpsError('订单当前不能申请封号退款', 409)
    if c.execute("SELECT 1 FROM claude_refund_claims WHERE order_id=? AND state!='rejected'", (order['id'],)).fetchone():
        raise OpsError('此订单已有封号退款申请，请查看原记录', 409)
    if c.execute("SELECT 1 FROM component_refunds WHERE order_id=? AND state!='rejected'", (order['id'],)).fetchone():
        raise OpsError('订单已有分项退款记录，请通过工单核对剩余可退金额', 409)
    if not order['renewal_of'] and c.execute("SELECT 1 FROM orders WHERE renewal_of=? AND status IN ('paid','delivering','delivered','completed','refund_requested')", (order['id'],)).fetchone():
        raise OpsError('请先处理已付款的关联续费订单，避免撤销其他有效权益', 409)


def evidence(c, order, receipt_id, occurred, directory, *, milliseconds=False):
    import client_authority as authority
    root = order['renewal_of'] or order['id']
    row = c.execute('SELECT * FROM client_reputation_receipts WHERE id=? AND user_id=? AND order_id=? AND issued_at<=? AND expires_at>?',
                    (receipt_id, order['user_id'], root, occurred if milliseconds else occurred*1000, occurred if milliseconds else occurred*1000)).fetchone()
    if not row or row['verdict'] != 'passed':
        raise OpsError('该检测回执不属于此订单，或封号时不在回执有效期内', 409)
    envelope = authority._open(directory, row['id'], row['sealed_envelope'])
    if authority.digest(json.dumps(envelope, sort_keys=True, separators=(',', ':'))) != row['envelope_digest']:
        raise OpsError('服务端检测证据校验失败，请联系维护人员', 503)
    value = json.loads(base64.b64decode(envelope['payload'], validate=True))
    if any(value.get(k) != row[v] for k, v in (('id','id'),('deviceId','device_id'),('reportId','report_id'),('sourceDigest','source_digest'),('issuedAt','issued_at'),('expiresAt','expires_at'),('verdict','verdict'))):
        raise OpsError('服务端检测证据归属不一致', 503)
    if value.get('evidenceMode') != 'live' or value.get('provider') != 'ipqs' or value.get('policyVersion') != 'ipqs-v1' or value.get('evidenceType') != 'commercial-ip-reputation':
        raise OpsError('此回执不是有效 IPQS 信誉证据；免费基础筛查不能替代保障审核', 409)
    return row


def accounts(c, order):
    root = order['renewal_of'] or order['id']
    return c.execute("SELECT id,email,status,expires_at FROM account_inventory WHERE order_id=? AND product_id='claude' AND status IN ('assigned','disabled','revoked') ORDER BY created_at DESC", (root,)).fetchall()


def options(c, order, data, directory):
    import claude_coverage
    chosen = basis(); live_order(c, order); stamp = incident(data)
    root = order['renewal_of'] or order['id']
    rows = c.execute("SELECT id,issued_at,expires_at FROM client_reputation_receipts WHERE user_id=? AND order_id=? AND verdict='passed' AND issued_at<=? AND expires_at>? ORDER BY issued_at DESC LIMIT 100",
                     (order['user_id'],root,stamp*1000,stamp*1000)).fetchall()
    receipts=[]
    for row in rows:
        try: evidence(c,order,row['id'],stamp,directory)
        except OpsError as error:
            if error.code==503: raise
            continue
        receipts.append(dict(row))
    windows=[dict(r) for r in c.execute('''SELECT DISTINCT v.id AS coverageId,v.account_id AS accountId,s.receipt_id AS receiptId,
      v.policy_id AS policyId,s.received_at AS receivedAt,s.until_at AS recordedUntil
      FROM claude_coverages v JOIN claude_coverage_samples s ON s.coverage_id=v.id
      WHERE v.order_id=? AND v.user_id=? AND s.accepted=1 AND s.received_at<=? AND s.until_at>?
      ORDER BY s.received_at DESC LIMIT 100''',(order['id'],order['user_id'],stamp*1000,stamp*1000))]
    return {'basis':chosen,'policy':POLICY,'occurred_at':stamp,'coverageWindows':windows,
            'coverageRequired':claude_coverage.required_at(c,stamp*1000),
            'accounts':[dict(r) for r in accounts(c,order)],'receipts':receipts,
            'notice':'检测通过不等于保障已生效。须核验真实封号及防护、出口等保障条件；HTTP 403 不能单独作为封号凭据。'}


def quote(c, order, data, directory):
    import claude_coverage
    chosen=basis();live_order(c,order);stamp=incident(data)
    account=next((r for r in accounts(c,order) if r['id']==data.get('account_id')),None)
    if not account or not account['expires_at'] or stamp>=account['expires_at']:
        raise OpsError('账号不属于该订单或封号时间不在账号有效期内',409)
    assigned=c.execute("SELECT MIN(created_at) FROM inventory_events WHERE account_id=? AND action='assign'",(account['id'],)).fetchone()[0]
    if assigned is None or assigned>stamp:
        raise OpsError('缺少封号前的账号分配证据，请通过工单核对',409)
    retired=c.execute("SELECT MIN(created_at) FROM inventory_events WHERE account_id=? AND action='revoke'",(account['id'],)).fetchone()[0]
    if retired is not None and retired<=stamp:
        raise OpsError('该账号在所填封号时间前已被回收',409)
    part=c.execute("SELECT * FROM order_components WHERE order_id=? AND kind='membership' AND state='active'",(order['id'],)).fetchone()
    if not part or part['starts'] is None or part['expires'] is None:
        raise OpsError('此订单缺少已确认的会员成交金额或有限服务期限，请人工核对',409)
    if order['renewal_of'] and not c.execute("SELECT 1 FROM account_renewals WHERE order_id=? AND account_id=? AND status='active' AND previous_expires_at<=? AND expires_at>?", (order['id'],account['id'],stamp,stamp)).fetchone():
        raise OpsError('封号时间不属于该账号的本次续费期限',409)
    receipt=evidence(c,order,txt(data,'receipt_id',100),stamp,directory)
    coverage=None
    if data.get('coverage_id'):
        coverage=claude_coverage.evidence(c,order,account['id'],receipt['id'],txt(data,'coverage_id',100),stamp*1000)
        chosen=coverage['policy']['basis']
    elif claude_coverage.required_at(c,stamp*1000):
        raise OpsError('此时段需关联已登记的防护采样窗口；没有记录请通过工单人工核对',409)
    amount=part['amount_cents'] if chosen=='membership' else order['amount_cents']
    result=prorate(amount,part['starts'],part['expires'],stamp)
    return {'basis':chosen,'policy':POLICY,'account_id':account['id'],'receipt_id':receipt['id'],
            'occurred_at':stamp,'term_start':part['starts'],'term_end':part['expires'],
            'paid_cents':amount,'quoted_cents':result,**({'coverage_id':coverage['coverageId'],'coverage_evidence':coverage} if coverage else {})}


def create(c, order, data, directory):
    value=quote(c,order,data,directory)
    if data.get('confirmed') is not True or data.get('policy')!=value['policy'] or data.get('basis')!=value['basis'] or type(data.get('quoted_cents')) is not int or data['quoted_cents']!=value['quoted_cents']:
        raise OpsError('退款规则或核算金额已变化，请重新预览并确认',409)
    reason=txt(data,'reason',2000)
    ident=str(uuid.uuid4())
    c.execute("INSERT INTO claude_refund_claims(id,order_id,account_id,receipt_id,basis,policy,occurred_at,term_start,term_end,paid_cents,quoted_cents,state,reason,created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,'requested',?,?)",
              (ident,order['id'],value['account_id'],value['receipt_id'],value['basis'],value['policy'],value['occurred_at'],value['term_start'],value['term_end'],value['paid_cents'],value['quoted_cents'],reason,int(time.time())))
    if value.get('coverage_id'):
        c.execute('UPDATE claude_refund_claims SET coverage_id=?,coverage_evidence=? WHERE id=?',(value['coverage_id'],json.dumps(value['coverage_evidence'],sort_keys=True,separators=(',',':')),ident))
    return ident,value


def listing(c, order_id):
    return [dict(r) for r in c.execute('SELECT * FROM claude_refund_claims WHERE order_id=? ORDER BY created_at,id',(order_id,))]


def pending(c, order_id, component_id=None):
    return c.execute("SELECT * FROM claude_refund_claims WHERE order_id=? AND state='requested' AND component_refund_id IS ?",(order_id,component_id)).fetchone()


def approved_amount(claim, data):
    if not claim:return None
    if data.get('coverage_verified') is not True:
        raise OpsError('请核验真实封号、保障资格及事发时防护与出口证据；信誉通过不能代替审核',409)
    txt(data,'review_note',2000)
    return claim['quoted_cents']


def reviewed(c, claim, user, state, note):
    if claim:
        c.execute('UPDATE claude_refund_claims SET state=?,review_note=?,reviewed_at=?,reviewer_id=? WHERE id=? AND state=\'requested\'',
                  (state,note,int(time.time()),user['id'],claim['id']))
