#!/usr/bin/env python3
"""Move existing local acceptance identities to the sole website authority.

Source remains untouched. Destination is backed up before a single transaction.
No session tokens, signing private keys or live payment claims are imported.
"""
import argparse,base64,hashlib,json,os,secrets,sqlite3,sys,time,uuid
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT))
import server as app
import account_vault,client_authority
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


def migrate(source,destination,apply=False,merge_empty_customers=False,defer_account_id=None):
    source=Path(source).resolve();destination=Path(destination).resolve()
    db=source/'business.sqlite';wal=source/'business.sqlite-wal'
    if apply and wal.exists():raise ValueError('请先停止旧业务服务并确认 WAL 已收拢后再迁移')
    uri=db.as_uri()+('?mode=ro' if wal.exists() else '?mode=ro&immutable=1')
    s=sqlite3.connect(uri,uri=True);s.row_factory=sqlite3.Row
    keys=json.loads((source/'secrets.json').read_text());key=bytes.fromhex(keys['encryption'])
    def decrypt(v):
        b=base64.b64decode(v);return json.loads(AESGCM(key).decrypt(b[:12],b[28:]+b[12:28],None))
    users=list(s.execute("SELECT * FROM users WHERE role!='admin'"));licenses=list(s.execute('SELECT * FROM licenses'))
    devices=list(s.execute('SELECT * FROM devices'));inventory=list(s.execute('SELECT * FROM inventory'))
    if defer_account_id and not any(i['id']==defer_account_id and i['state']=='assigned' for i in inventory):raise ValueError('待验证分配的原账号不存在或未分配')
    user_ids={u['id'] for u in users}
    archive_only=[l for l in licenses if l['user_id'] not in user_ids and l['trial'] and not l['order_id'] and not any(d['license_id']==l['id'] for d in devices) and not any(i['license_id']==l['id'] for i in inventory)]
    archived_ids={l['id'] for l in archive_only};licenses=[l for l in licenses if l['id'] not in archived_ids]
    if s.execute("SELECT 1 FROM records WHERE kind IN ('exit','exit-assignment','renewal') LIMIT 1").fetchone():raise ValueError('存在待迁移的线路或续费关系，不能自动切换')
    if any(i['kind']!='claude-session' for i in inventory):raise ValueError('存在未适配库存，未修改目标')
    if len({d['license_id'] for d in devices})!=len(devices):raise ValueError('存在多设备授权，需先核对')
    tickets=[(r,json.loads(r['data'])) for r in s.execute("SELECT * FROM records WHERE kind='ticket'")]
    if any(m.get('attachments') for _,d in tickets for m in d.get('messages',[])):raise ValueError('历史工单包含附件，需先迁移附件后切换')
    summary={'users':len(users),'licenses':len(licenses),'devices':len(devices),'accounts':len(inventory),'tickets':len(tickets),'archived_unbound_admin_trials':len(archive_only),'applied':False}
    if not apply:return summary
    os.umask(0o077);app.DATA=destination;app.DB=destination/'chenglu.sqlite3'
    backup=destination/('before-unified-'+time.strftime('%Y%m%d-%H%M%S')+'-'+secrets.token_hex(3));backup.mkdir(mode=0o700)
    with app.connect() as c,sqlite3.connect(backup/'chenglu.sqlite3') as b:c.backup(b)
    (backup/'account-vault.key').write_bytes(account_vault.read_key(destination))
    with sqlite3.connect(backup/'source-business.sqlite') as b:s.backup(b)
    # Source decryption key remains in its original private data directory.
    app.initialize()
    with app.connect() as c:
        c.execute('BEGIN IMMEDIATE')
        c.execute('CREATE TABLE IF NOT EXISTS local_business_migrations(instance TEXT PRIMARY KEY,created INTEGER NOT NULL,summary TEXT NOT NULL)')
        if c.execute('SELECT 1 FROM local_business_migrations WHERE instance=?',(keys['instanceId'],)).fetchone():return summary|{'duplicate':True}
        mapping={};now=int(time.time())
        for u in users:
            existing=c.execute('SELECT * FROM users WHERE email=?',(u['email'],)).fetchone()
            if existing:
                empty=existing['role']=='customer' and not any(c.execute('SELECT 1 FROM '+table+' WHERE user_id=?',(existing['id'],)).fetchone() for table in ('orders','client_licenses','tickets'))
                if not merge_empty_customers or not empty:raise ValueError('目标已有同名客户；仅可显式合并无订单、授权和工单的同邮箱客户，未提交迁移')
                mapping[u['id']]=existing['id']
            else:
                c.execute('INSERT INTO users VALUES(?,?,?,?,?)',(u['id'],u['email'],'scrypt$'+u['password'],'customer',u['created']//1000));mapping[u['id']]=u['id']
            if u['disabled']:c.execute('INSERT OR REPLACE INTO client_customer_status VALUES(?,1)',(mapping[u['id']],))
        for l in licenses:
            if l['user_id'] not in mapping:raise ValueError('授权所属客户未迁移')
            plan=s.execute('SELECT * FROM plans WHERE id=?',(l['plan_id'],)).fetchone()
            order_id=l['order_id'] or 'migration_'+l['id'].replace('-','')
            products=[{'id':'claude' if plan['account'] else 'software','name':'本机验收授权迁移','sku':'bundle-pro' if plan['account'] else 'software-lifetime'}]
            c.execute('INSERT INTO orders(id,user_id,products,notes,status,amount_cents,plan,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)',(order_id,mapping[l['user_id']],json.dumps(products,ensure_ascii=False),'本机验收数据迁移；保留原授权期限与绑定，不代表真实付款。','paid' if l['state']=='active' else 'cancelled',0,'迁移原授权；未登记收款',l['starts']//1000,now))
            code='CL-'+secrets.token_hex(24).upper();values={'code':code,'exits':[]}
            device=next((d for d in devices if d['license_id']==l['id']),None)
            installation=device['installation'] if device else None
            c.execute('INSERT INTO client_licenses(id,order_id,user_id,code_hash,secret,key_id,enabled,starts,expires,revision,installation,created) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',(l['id'],order_id,mapping[l['user_id']],client_authority.digest(code),client_authority._seal(destination,l['id'],values),account_vault.key_id(account_vault.read_key(destination)),int(l['state']=='active'),l['starts']//1000,l['expires']//1000 if l['expires'] else None,1,installation,now))
            if device:
                c.execute('INSERT INTO client_devices(id,license_id,token_hash,secret,request_key,retry_until,last_seen,revoked) VALUES(?,?,?,?,?,?,?,?)',(device['id'],l['id'],device['token_hash'],'','migrated-existing-binding',0,device['last_seen']//1000,device['revoked']))
        pending=[]
        for i in inventory:
            v=decrypt(i['secret']);email=v['email'];existing=c.execute('SELECT * FROM account_inventory WHERE email=?',(email,)).fetchone()
            if existing and existing['order_id']:raise ValueError('目标账号已有分配，未提交迁移')
            ident=existing['id'] if existing else i['id'];l=c.execute('SELECT * FROM client_licenses WHERE id=?',(i['license_id'],)).fetchone() if i['license_id'] else None
            if i['state']=='assigned' and not l:raise ValueError('账号缺少对应授权')
            # A Free account keeps its Free label; the date is access duration,
            # never evidence that a paid membership was purchased.
            expiry=l['expires'] if l else None
            state={'assigned':'assigned','available':'registered_pending_subscription','quarantine':'disabled','replaced':'disabled'}.get(i['state'],'disabled')
            order_id=l['order_id'] if l else None
            if i['id']==defer_account_id:
                state='ready';order_id=None
                pending.append({'account_id':ident,'license_id':l['id'],'user_id':l['user_id'],'order_id':l['order_id']})
            note='从本机既有分配迁移；平台权益：'+str(v.get('tier','待核实'))+'；有效期表示交付授权期限，不表示已购买平台会员。'
            if existing:
                c.execute('UPDATE account_inventory SET status=?,order_id=?,expires_at=?,evidence=?,version=version+1 WHERE id=?',(state,order_id,expiry,note,ident))
            else:
                batch='migration_'+uuid.uuid4().hex
                c.execute('INSERT INTO mailbox_batches VALUES(?,?,?,?)',(batch,email.rsplit('@',1)[-1],'claude',now))
                c.execute('INSERT INTO account_inventory(id,batch_id,email,product_id,status,expires_at,order_id,evidence,created_at) VALUES(?,?,?,?,?,?,?,?,?)',(ident,batch,email,'claude',state,expiry,order_id,note,i['created']//1000))
            if v.get('loginMode')!='gmail_automatic':raise ValueError('旧账号登录资料需要单独迁移')
            values={'email_login':True,'client_login':True,'session_key':'','pickup_url':'','instructions':note,'tier':v.get('tier','待核实')}
            old=c.execute('SELECT version FROM account_credentials WHERE account_id=?',(ident,)).fetchone();version=(old['version'] if old else 0)+1
            a=c.execute('SELECT * FROM account_inventory WHERE id=?',(ident,)).fetchone();nonce=secrets.token_bytes(12);vault_key=account_vault.read_key(destination)
            encrypted=base64.b64encode(nonce+AESGCM(vault_key).encrypt(nonce,json.dumps(values).encode(),account_vault.aad(a,version))).decode()
            c.execute('INSERT OR REPLACE INTO account_credentials(account_id,encrypted,key_id,version,updated_at,customer_ready,email_login,client_login) VALUES(?,?,?,?,?,1,1,1)',(ident,encrypted,account_vault.key_id(vault_key),version,now))
            c.execute('INSERT INTO inventory_events(account_id,action,note,created_at) VALUES(?,?,?,?)',(ident,'migration',note,now))
        # Keep support history and author role, without copying old admin login.
        admin=c.execute("SELECT id FROM users WHERE role='admin' ORDER BY created_at LIMIT 1").fetchone()
        for row,d in tickets:
            if row['owner'] not in mapping:raise ValueError('工单所属客户未迁移')
            status={'closed':'closed','answered':'replied'}.get(d.get('state'),'open')
            c.execute('INSERT INTO tickets VALUES(?,?,?,?,?,?,?)',(row['id'],mapping[row['owner']],None,d.get('title') or d.get('subject') or '本机历史工单',status,row['created']//1000,row['updated']//1000))
            for m in d.get('messages',[]):
                author=admin['id'] if m.get('role')=='admin' and admin else mapping.get(m.get('author'))
                if not author:raise ValueError('工单回复作者未迁移')
                c.execute('INSERT INTO messages(ticket_id,user_id,body,created_at) VALUES(?,?,?,?)',(row['id'],author,m['body'],m['created']//1000))
        summary['pending_assignments']=pending
        c.execute('INSERT INTO local_business_migrations VALUES(?,?,?)',(keys['instanceId'],now,json.dumps(summary)))
    summary.update(applied=True,backup=str(backup));return summary

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--source',type=Path,required=True);p.add_argument('--data-dir',type=Path,required=True);p.add_argument('--apply',action='store_true');p.add_argument('--defer-account-id',help='将指定原账号迁为待分配，用于管理员现场完成原归属分配验收');p.add_argument('--merge-empty-customers',action='store_true',help='合并完全同邮箱且无订单、授权和工单的客户，保留官网密码');a=p.parse_args()
    try:print(json.dumps(migrate(a.source,a.data_dir,a.apply,a.merge_empty_customers,a.defer_account_id),ensure_ascii=False))
    except Exception as e:raise SystemExit(type(e).__name__+': '+str(e))
