import {DatabaseSync} from 'node:sqlite';
import {mkdirSync,chmodSync} from 'node:fs';
import {join} from 'node:path';
import {randomBytes,scryptSync,scrypt,timingSafeEqual} from 'node:crypto';
import {promisify} from 'node:util';
const derive=promisify(scrypt);

export function validatePolicy(p={}) {
  if(!p||typeof p!=='object'||Array.isArray(p)||Object.keys(p).some(k=>!['monthlyBytes','rateMbps','connections','overage','existingConnections','graceSeconds'].includes(k)))throw Error('Unknown or invalid ingress policy');
  const result={};
  for(const k of ['monthlyBytes','rateMbps','connections']){
    const v=p[k]??null;
    if(v!==null&&(!Number.isSafeInteger(v)||v<1||v>Number.MAX_SAFE_INTEGER))throw Error('Invalid '+k);
    result[k]=v;
  }
  result.overage=p.overage??'suspend';
  result.existingConnections=p.existingConnections??'disconnect';
  result.graceSeconds=p.graceSeconds??null;
  if(!['suspend','notify'].includes(result.overage)||!['disconnect','grace'].includes(result.existingConnections))throw Error('Explicit overage and connection policy required');
  if(result.existingConnections==='grace'&&(!Number.isInteger(result.graceSeconds)||result.graceSeconds<1||result.graceSeconds>86400))throw Error('Invalid graceSeconds');
  if(result.existingConnections!=='grace'&&result.graceSeconds!==null)throw Error('Unexpected graceSeconds');
  return result;
}

export class IngressStore {
  constructor(folder,{clock=Date.now}={}){
    this.folder=folder;this.now=clock;mkdirSync(folder,{recursive:true,mode:0o700});chmodSync(folder,0o700);
    this.db=new DatabaseSync(join(folder,'ingress.sqlite'));chmodSync(join(folder,'ingress.sqlite'),0o600);
    this.db.exec(`PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS users(username TEXT PRIMARY KEY,salt TEXT NOT NULL,digest TEXT NOT NULL,epoch INTEGER NOT NULL,enabled INTEGER NOT NULL,expires INTEGER,disabled_at INTEGER,policy TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS usage(username TEXT NOT NULL,period TEXT NOT NULL,upload INTEGER NOT NULL,download INTEGER NOT NULL,PRIMARY KEY(username,period));
      CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY AUTOINCREMENT,username TEXT,kind TEXT NOT NULL,at INTEGER NOT NULL);`);
    if(!this.db.prepare('PRAGMA table_info(users)').all().some(c=>c.name==='revision'))this.db.exec('ALTER TABLE users ADD COLUMN revision INTEGER NOT NULL DEFAULT 1');
    if(!this.db.prepare('PRAGMA table_info(users)').all().some(c=>c.name==='binding'))this.db.exec('ALTER TABLE users ADD COLUMN binding TEXT');
  }
  get(username){const r=this.db.prepare('SELECT * FROM users WHERE username=?').get(username);return r?{...r,policy:JSON.parse(r.policy)}:null}
  setUser({username,password,enabled=true,expires=null,policy={},expectedRevision=0,binding}){
    if(!/^[a-zA-Z0-9_-]{1,80}$/.test(username||'')||typeof enabled!=='boolean'||(expires!==null&&(!Number.isSafeInteger(expires)||expires<0)))throw Error('Invalid user');
    this.db.exec('BEGIN IMMEDIATE');try{
    const old=this.get(username),p=validatePolicy(policy);
    if(binding!==undefined&&(typeof binding!=='string'||!/^cl_[a-f0-9]{64}$/.test(binding)))throw Error('Invalid binding');
    if(old&&binding!==undefined&&binding!==old.binding)throw Error('Immutable user binding');
    binding=old?.binding??binding??null;
    if(!Number.isSafeInteger(expectedRevision)||expectedRevision!==(old?.revision??0))throw Error('Stale user revision; read status before updating');
    if(password!==undefined&&(typeof password!=='string'||password.length<24||password.length>256||/[\x00-\x20\x7f:]/.test(password)))throw Error('Credential must contain 24–256 non-whitespace characters');
    if(!old&&password===undefined)throw Error('New user requires credential');
    const salt=password===undefined?old.salt:randomBytes(16).toString('hex');
    const digest=password===undefined?old.digest:scryptSync(password,salt,32).toString('hex');
    const epoch=(old?.epoch??0)+(password!==undefined?1:0);
    const disabled=enabled?null:old?.disabled_at??this.now();
    this.db.prepare('INSERT INTO users(username,salt,digest,epoch,enabled,expires,disabled_at,policy,revision,binding) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(username) DO UPDATE SET salt=excluded.salt,digest=excluded.digest,epoch=excluded.epoch,enabled=excluded.enabled,expires=excluded.expires,disabled_at=excluded.disabled_at,policy=excluded.policy,revision=excluded.revision,binding=excluded.binding').run(username,salt,digest,epoch,enabled?1:0,expires,disabled,JSON.stringify(p),expectedRevision+1,binding);
    this.event(username,password===undefined?'policy-updated':'credential-rotated');this.db.exec('COMMIT');return this.status(username);
    }catch(e){this.db.exec('ROLLBACK');throw e}
  }
  disable(username){const result=this.db.prepare('UPDATE users SET revision=revision+CASE WHEN enabled=1 THEN 1 ELSE 0 END,enabled=0,disabled_at=COALESCE(disabled_at,?) WHERE username=?').run(this.now(),username);if(!result.changes)throw Error('Unknown user');this.event(username,'disabled');return this.status(username)}
  async authenticate(header){
    if(typeof header!=='string'||header.length>1024||!/^Basic [A-Za-z0-9+/]+={0,2}$/.test(header))return null;
    const raw=Buffer.from(header.slice(6),'base64').toString('utf8'),split=raw.indexOf(':');
    if(split<1)return null;const u=this.get(raw.slice(0,split)),password=raw.slice(split+1);
    if(!u||password.length>256||!this.active(u))return null;
    const digest=await derive(password,u.salt,32),current=this.get(u.username);
    // A revoke/rotation during asynchronous password derivation wins.
    return current&&current.epoch===u.epoch&&this.active(current)&&timingSafeEqual(digest,Buffer.from(current.digest,'hex'))?current:null;
  }
  active(u){return !!u?.enabled&&(u.expires===null||u.expires>this.now())}
  stoppedAt(u){return Math.min(u.enabled?Infinity:u.disabled_at??this.now(),u.expires??Infinity)}
  usage(username){const period=new Date(this.now()).toISOString().slice(0,7),r=this.db.prepare('SELECT * FROM usage WHERE username=? AND period=?').get(username,period);return {period,uploadBytes:r?.upload??0,downloadBytes:r?.download??0}}
  // One atomic transaction reserves bytes before forwarding. A crash can
  // conservatively overcount reserved bytes, but cannot reset/undercount quota.
  charge(username,direction,bytes,{epoch}={}){
    if(!['upload','download'].includes(direction)||!Number.isSafeInteger(bytes)||bytes<0)throw Error('Invalid meter');
    this.db.exec('BEGIN IMMEDIATE');
    try{
      const u=this.get(username);if(!u)throw Error('Unknown user');
      if(epoch!==undefined&&(u.epoch!==epoch||(!this.active(u)&&!(u.policy.existingConnections==='grace'&&this.now()<this.stoppedAt(u)+u.policy.graceSeconds*1000))))throw Error('Access ended');
      const usage=this.usage(username),total=usage.uploadBytes+usage.downloadBytes+bytes;
      if(!Number.isSafeInteger(total))throw Error('Meter overflow');
      if(u.policy.monthlyBytes!==null&&u.policy.overage==='suspend'&&total>u.policy.monthlyBytes){this.db.exec('ROLLBACK');return false}
      this.db.prepare('INSERT INTO usage VALUES(?,?,?,?) ON CONFLICT(username,period) DO UPDATE SET upload=upload+excluded.upload,download=download+excluded.download').run(username,usage.period,direction==='upload'?bytes:0,direction==='download'?bytes:0);
      if(u.policy.monthlyBytes!==null&&usage.uploadBytes+usage.downloadBytes<u.policy.monthlyBytes&&total>=u.policy.monthlyBytes)this.event(username,'quota-threshold');
      this.db.exec('COMMIT');return true;
    }catch(e){this.db.exec('ROLLBACK');throw e}
  }
  event(username,kind){this.db.prepare('INSERT INTO events(username,kind,at) VALUES(?,?,?)').run(username,kind,this.now());this.db.prepare('DELETE FROM events WHERE id <= (SELECT COALESCE(MAX(id),0)-10000 FROM events)').run()}
  status(username){const u=this.get(username);if(!u)return null;const usage=this.usage(username),quotaReached=u.policy.monthlyBytes!==null&&usage.uploadBytes+usage.downloadBytes>=u.policy.monthlyBytes;return {username,binding:u.binding,revision:u.revision,enabled:!!u.enabled,effective:this.active(u),expires:u.expires,epoch:u.epoch,policy:u.policy,usage,quotaReached,accessState:!this.active(u)?'disabled-or-expired':quotaReached&&u.policy.overage==='suspend'?'quota-exhausted':'active',measuredAt:this.now()}}
  close(){this.db.close()}
}
