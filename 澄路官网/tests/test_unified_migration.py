import sys,json,sqlite3,tempfile,unittest,hashlib,base64,os,time
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'scripts'))
import migrate_local_business as migration
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.scrypt import Scrypt

class Migration(unittest.TestCase):
 def test_preserves_binding_password_and_free_tier_without_money(self):
  self.run_migration(False)
 def test_explicit_empty_customer_merge_preserves_website_identity(self):
  self.run_migration(True)
 def test_defer_original_assignment_for_live_operator_acceptance(self):
  self.run_migration(False,True)
 def run_migration(self,merge_existing,defer=False):
  with tempfile.TemporaryDirectory() as folder:
   root=Path(folder);source=root/'source';source.mkdir();dest=root/'website';dest.mkdir()
   old_data,old_db=migration.app.DATA,migration.app.DB
   try:
    migration.app.DATA=dest;migration.app.DB=dest/'chenglu.sqlite3';migration.app.initialize()
    key=os.urandom(32);(source/'secrets.json').write_text(json.dumps({'encryption':key.hex(),'instanceId':'test-instance-123456'}))
    with sqlite3.connect(source/'business.sqlite') as c:
     c.executescript('''CREATE TABLE users(id,email,password,role,created,disabled);CREATE TABLE licenses(id,user_id,order_id,plan_id,state,starts,expires,trial);CREATE TABLE devices(id,license_id,installation,token_hash,last_seen,revoked);CREATE TABLE inventory(id,secret,state,license_id,kind,created);CREATE TABLE plans(id,account);CREATE TABLE records(kind,id,owner,data,created,updated);''')
     salt='a'*32;password='Existing-password-93751';hashed=Scrypt(salt=salt.encode(),length=64,n=16384,r=8,p=1).derive(password.encode()).hex();now=int(time.time()*1000)
     c.execute('INSERT INTO users VALUES(?,?,?,?,?,?)',('user','migrate@example.test',salt+':'+hashed,'customer',now,0));c.execute('INSERT INTO plans VALUES(?,?)',('bundle',1))
     c.execute('INSERT INTO licenses VALUES(?,?,?,?,?,?,?,?)',('license','user','order','bundle','active',now,now+86400000,0))
     c.execute('INSERT INTO licenses VALUES(?,?,?,?,?,?,?,?)',('admin-trial','old-admin',None,'bundle','active',now,now+86400000,1))
     c.execute('INSERT INTO devices VALUES(?,?,?,?,?,?)',('device','license','mac-'+'a'*64,'existing-token-hash',now,0))
     nonce=os.urandom(12);raw=AESGCM(key).encrypt(nonce,json.dumps({'email':'free@example.test','loginMode':'gmail_automatic','tier':'Free'}).encode(),None);sealed=base64.b64encode(nonce+raw[-16:]+raw[:-16]).decode()
     c.execute('INSERT INTO inventory VALUES(?,?,?,?,?,?)',('stock',sealed,'assigned','license','claude-session',now))
     c.execute('INSERT INTO records VALUES(?,?,?,?,?,?)',('ticket','ticket1','user',json.dumps({'title':'旧工单标题','state':'open','messages':[{'author':'user','role':'user','body':'旧工单正文','attachments':[],'created':now}]}),now,now))
    original=(source/'business.sqlite').read_bytes()
    if merge_existing:
     with migration.app.connect() as c:c.execute('INSERT INTO users VALUES(?,?,?,?,?)',('website-user','migrate@example.test',migration.app.password_hash('website-password'),'customer',now//1000))
     with self.assertRaises(ValueError):migration.migrate(source,dest,True)
    result=migration.migrate(source,dest,True,merge_empty_customers=merge_existing,defer_account_id='stock' if defer else None);self.assertTrue(result['applied']);self.assertEqual(result['archived_unbound_admin_trials'],1)
    self.assertEqual(original,(source/'business.sqlite').read_bytes())
    with migration.app.connect() as c:
     stock=c.execute('SELECT * FROM account_inventory').fetchone()
     self.assertEqual(stock['status'],'ready' if defer else 'assigned')
     self.assertEqual(stock['order_id'],None if defer else 'order')
     if defer:self.assertEqual(result['pending_assignments'],[{'account_id':'stock','license_id':'license','user_id':'user','order_id':'order'}])
     self.assertEqual(c.execute('SELECT token_hash FROM client_devices').fetchone()[0],'existing-token-hash')
     self.assertEqual(c.execute('SELECT user_id FROM client_licenses').fetchone()[0],'website-user' if merge_existing else 'user')
     self.assertEqual(c.execute('SELECT installation FROM client_licenses').fetchone()[0],'mac-'+'a'*64)
     self.assertEqual(c.execute('SELECT amount_cents FROM orders').fetchone()[0],0)
     u=c.execute('SELECT * FROM users').fetchone();self.assertEqual(u['id'],'website-user' if merge_existing else 'user');self.assertTrue(migration.app.check_password('website-password' if merge_existing else password,u['password']));self.assertFalse(migration.app.check_password('wrong',u['password']))
     self.assertEqual(c.execute('SELECT subject FROM tickets').fetchone()[0],'旧工单标题')
     self.assertEqual(c.execute('SELECT body FROM messages').fetchone()[0],'旧工单正文')
     self.assertIn('Free',c.execute('SELECT evidence FROM account_inventory').fetchone()[0])
    self.assertTrue(migration.migrate(source,dest,True)['duplicate'])
   finally:migration.app.DATA,migration.app.DB=old_data,old_db

if __name__=='__main__':unittest.main()
