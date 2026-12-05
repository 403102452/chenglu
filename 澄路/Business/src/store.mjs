import {DatabaseSync} from 'node:sqlite';
import {mkdirSync,existsSync,writeFileSync,readFileSync,chmodSync} from 'node:fs';
import {join} from 'node:path';
import {randomBytes,randomUUID,generateKeyPairSync,createHash,createCipheriv,createDecipheriv,sign} from 'node:crypto';
export const hash=value=>createHash('sha256').update(value).digest('hex');
export class Store {
  constructor(folder){
    process.umask(0o077);
    mkdirSync(folder,{recursive:true,mode:0o700});chmodSync(folder,0o700);this.folder=folder;
    const file=join(folder,'secrets.json');
    if(!existsSync(file)){
      const pair=generateKeyPairSync('ed25519');
      writeFileSync(file,JSON.stringify({encryption:randomBytes(32).toString('hex'),payments:randomBytes(32).toString('hex'),privateKey:pair.privateKey.export({type:'pkcs8',format:'pem'}),publicKey:pair.publicKey.export({type:'spki',format:'pem'})}),{mode:0o600,flag:'wx'});
    }
    this.keys=JSON.parse(readFileSync(file,'utf8'));if(!this.keys.instanceId){this.keys.instanceId=randomUUID();writeFileSync(file,JSON.stringify(this.keys),{mode:0o600})}writeFileSync(join(folder,'public-key.pem'),this.keys.publicKey,{mode:0o600});this.db=new DatabaseSync(join(folder,'business.sqlite'));chmodSync(join(folder,'business.sqlite'),0o600);
    this.db.exec(`PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS users(id TEXT PRIMARY KEY,email TEXT UNIQUE NOT NULL,password TEXT NOT NULL,role TEXT NOT NULL,contact TEXT NOT NULL DEFAULT '',created INTEGER NOT NULL,disabled INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE IF NOT EXISTS sessions(token TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),expires INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS agreements(user_id TEXT NOT NULL REFERENCES users(id),version TEXT NOT NULL,accepted INTEGER NOT NULL,PRIMARY KEY(user_id,version));
      CREATE TABLE IF NOT EXISTS plans(id TEXT PRIMARY KEY,name TEXT NOT NULL,price INTEGER NOT NULL CHECK(price>=0),days INTEGER NOT NULL CHECK(days>=0),tier INTEGER NOT NULL,devices INTEGER NOT NULL,account INTEGER NOT NULL DEFAULT 0,active INTEGER NOT NULL DEFAULT 1);
      CREATE TABLE IF NOT EXISTS orders(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),kind TEXT NOT NULL,plan_id TEXT REFERENCES plans(id),amount INTEGER NOT NULL CHECK(amount>0),currency TEXT NOT NULL DEFAULT 'CNY',state TEXT NOT NULL,request_key TEXT NOT NULL,created INTEGER NOT NULL,paid INTEGER,refunded INTEGER,UNIQUE(user_id,request_key));
      CREATE TABLE IF NOT EXISTS payment_events(id TEXT PRIMARY KEY,order_id TEXT NOT NULL REFERENCES orders(id),digest TEXT NOT NULL,created INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS ledger(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),order_id TEXT REFERENCES orders(id),delta INTEGER NOT NULL,kind TEXT NOT NULL,created INTEGER NOT NULL,UNIQUE(order_id,kind));
      CREATE TABLE IF NOT EXISTS licenses(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),order_id TEXT UNIQUE REFERENCES orders(id),plan_id TEXT NOT NULL REFERENCES plans(id),code_hash TEXT UNIQUE NOT NULL,code_secret TEXT NOT NULL,state TEXT NOT NULL,starts INTEGER NOT NULL,expires INTEGER,trial INTEGER NOT NULL DEFAULT 0);
      CREATE UNIQUE INDEX IF NOT EXISTS one_trial ON licenses(user_id) WHERE trial=1;
      CREATE TABLE IF NOT EXISTS devices(id TEXT PRIMARY KEY,user_id TEXT NOT NULL REFERENCES users(id),license_id TEXT NOT NULL REFERENCES licenses(id),installation TEXT NOT NULL,name TEXT NOT NULL,platform TEXT NOT NULL,token_hash TEXT NOT NULL UNIQUE,revoked INTEGER NOT NULL DEFAULT 0,last_seen INTEGER NOT NULL,config_version INTEGER NOT NULL DEFAULT 0,UNIQUE(user_id,installation));
      CREATE TABLE IF NOT EXISTS inventory(id TEXT PRIMARY KEY,label TEXT NOT NULL,kind TEXT NOT NULL,secret TEXT NOT NULL,state TEXT NOT NULL,license_id TEXT REFERENCES licenses(id),user_id TEXT REFERENCES users(id),created INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS records(kind TEXT NOT NULL,id TEXT PRIMARY KEY,owner TEXT REFERENCES users(id),data TEXT NOT NULL,created INTEGER NOT NULL,updated INTEGER NOT NULL);
      CREATE INDEX IF NOT EXISTS records_kind_owner ON records(kind,owner);
      CREATE TABLE IF NOT EXISTS audit(id INTEGER PRIMARY KEY AUTOINCREMENT,actor TEXT,action TEXT NOT NULL,target TEXT,detail TEXT NOT NULL,created INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
    `);
    this.run('INSERT OR IGNORE INTO meta VALUES(?,?)','config_revision','1');
  }
  get(sql,...args){return this.db.prepare(sql).get(...args)}
  all(sql,...args){return this.db.prepare(sql).all(...args)}
  run(sql,...args){return this.db.prepare(sql).run(...args)}
  transaction(fn){
    const depth=this.transactionDepth||0,savepoint='chenglu_nested_'+depth;
    this.db.exec(depth?'SAVEPOINT '+savepoint:'BEGIN IMMEDIATE');this.transactionDepth=depth+1;
    try{const value=fn();if(value&&typeof value.then==='function')throw new Error('Transactions require synchronous callbacks');this.db.exec(depth?'RELEASE SAVEPOINT '+savepoint:'COMMIT');return value}
    catch(error){if(depth){this.db.exec('ROLLBACK TO SAVEPOINT '+savepoint);this.db.exec('RELEASE SAVEPOINT '+savepoint)}else this.db.exec('ROLLBACK');throw error}
    finally{this.transactionDepth=depth}
  }
  audit(actor,action,target,detail={}){this.run('INSERT INTO audit(actor,action,target,detail,created) VALUES(?,?,?,?,?)',actor,action,target,JSON.stringify(detail),Date.now())}
  record(kind,id,owner,data){const now=Date.now();this.run('INSERT INTO records VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data,updated=excluded.updated',kind,id,owner,JSON.stringify(data),now,now);return {id,...data}}
  records(kind,owner){return (owner===undefined?this.all('SELECT * FROM records WHERE kind=? ORDER BY created DESC',kind):this.all('SELECT * FROM records WHERE kind=? AND owner=? ORDER BY created DESC',kind,owner)).map(r=>({...r,data:JSON.parse(r.data)}))}
  recordByID(kind,id){const r=this.get('SELECT * FROM records WHERE kind=? AND id=?',kind,id);return r?{...r,data:JSON.parse(r.data)}:null}
  encrypt(value){const iv=randomBytes(12),cipher=createCipheriv('aes-256-gcm',Buffer.from(this.keys.encryption,'hex'),iv);const data=Buffer.concat([cipher.update(JSON.stringify(value)),cipher.final()]);return Buffer.concat([iv,cipher.getAuthTag(),data]).toString('base64')}
  decrypt(value){const b=Buffer.from(value,'base64'),cipher=createDecipheriv('aes-256-gcm',Buffer.from(this.keys.encryption,'hex'),b.subarray(0,12));cipher.setAuthTag(b.subarray(12,28));return JSON.parse(Buffer.concat([cipher.update(b.subarray(28)),cipher.final()]).toString('utf8'))}
  signed(value){const payload=Buffer.from(JSON.stringify(value));return {payload:payload.toString('base64'),signature:sign(null,payload,this.keys.privateKey).toString('base64'),keyId:hash(this.keys.publicKey).slice(0,16)}}
  revision(){return Number(this.get('SELECT value FROM meta WHERE key=?','config_revision').value)}
  bump(){const n=this.revision()+1;this.run('UPDATE meta SET value=? WHERE key=?',String(n),'config_revision');return n}
  close(){this.db.close()}
}
