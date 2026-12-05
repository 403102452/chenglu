"""Bounded single-instance operations. No vendor API or payment actions."""
import contextlib,datetime,fcntl,hashlib,io,json,os,shutil,socket,sqlite3,ssl,stat,tempfile,time,urllib.request,zipfile
from pathlib import Path
import sys
sys.path.insert(0,str(Path(__file__).resolve().parent/'scripts'))
import database_admin

MAX_BYTES=128*1024*1024
MAGIC=b'CHENGLU-BACKUP-1\n'
class OpsRuntimeError(Exception):pass

def private_bytes(path,limit=MAX_BYTES):
    path=Path(path)
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
    with os.fdopen(fd,'rb') as f:
        st=os.fstat(f.fileno())
        if not stat.S_ISREG(st.st_mode) or st.st_mode&0o077 or st.st_size>limit or st.st_nlink!=1:raise OpsRuntimeError('私有文件类型、权限或大小不正确')
        data=f.read(limit+1)
    if len(data)>limit:raise OpsRuntimeError('文件超出备份上限')
    return data

def exclusive(path,data):
    with os.fdopen(os.open(path,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),'wb') as f:
        f.write(data);f.flush();os.fsync(f.fileno())

def key(path):
    value=private_bytes(path,32)
    if len(value)!=32:raise OpsRuntimeError('备份加密密钥必须为 32 字节')
    return value

@contextlib.contextmanager
def lock(folder):
    folder=Path(folder);folder.mkdir(mode=0o700,parents=True,exist_ok=True)
    fd=os.open(folder/'ops.lock',os.O_CREAT|os.O_WRONLY|os.O_NOFOLLOW,0o600)
    try:
        fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB);yield
    finally:os.close(fd)

def make_backup(config):
    """One authenticated archive: consistent DB + vault key + private config. No plaintext export."""
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    secret=key(config['backup_key_file']);folder=Path(config['backup_dir']);folder.mkdir(mode=0o700,parents=True,exist_ok=True)
    private=Path(config['private_dir']).resolve();keypath=Path(config['backup_key_file']).resolve()
    if not private.is_dir() or keypath.is_relative_to(private):raise OpsRuntimeError('配置目录必须存在；备份加密密钥须与配置目录分开保存')
    with tempfile.TemporaryDirectory(dir=folder) as temp:
        snapshot=Path(temp)/'snapshot.sqlite3';database_admin.backup_database(config['database'],snapshot)
        database_admin.verify_backup(snapshot)
        stream=io.BytesIO();size=0
        with zipfile.ZipFile(stream,'w',compression=zipfile.ZIP_DEFLATED) as archive:
            for source in sorted(Path(temp).iterdir()):
                raw=private_bytes(source);size+=len(raw)
                if size>MAX_BYTES:raise OpsRuntimeError('备份超过 128 MiB，请升级为流式备份方案')
                archive.writestr('database/'+source.name,raw)
            files=list(private.rglob('*'))
            if len(files)>1000:raise OpsRuntimeError('私有配置文件数量过多')
            for source in sorted(files):
                if source.is_symlink():raise OpsRuntimeError('私有配置目录不得包含符号链接')
                if source.is_dir():continue
                raw=private_bytes(source);size+=len(raw)
                if size>MAX_BYTES:raise OpsRuntimeError('备份超过 128 MiB，请升级为流式备份方案')
                archive.writestr('private/'+str(source.relative_to(private)),raw)
        nonce=os.urandom(12);payload=MAGIC+nonce+AESGCM(secret).encrypt(nonce,stream.getvalue(),MAGIC)
        name='chenglu-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S')+'-'+os.urandom(4).hex()+'.clbackup'
        output=folder/name;exclusive(output,payload)
    remote=config.get('mirror_dir');mirrored=False
    if remote:
        remote=Path(remote)
        if not remote.is_dir() or remote.resolve()==folder.resolve():raise OpsRuntimeError('独立备份目的目录未就绪')
        exclusive(remote/name,payload)
        if hashlib.sha256((remote/name).read_bytes()).digest()!=hashlib.sha256(payload).digest():raise OpsRuntimeError('独立副本校验失败')
        mirrored=True
    # Retention only touches verified format archives created with our exact name shape.
    import re
    retain=config.get('retain',14)
    if type(retain) is not int or not 2<=retain<=365:raise OpsRuntimeError('备份保留数量须为 2–365')
    candidates=sorted([p for p in folder.glob('chenglu-*.clbackup') if re.fullmatch(r'chenglu-\d{8}T\d{6}-[a-f0-9]{8}\.clbackup',p.name) and p.is_file() and not p.is_symlink()],key=lambda p:p.name,reverse=True)
    for old in candidates[retain:]:old.unlink()
    return {'archive':output.name,'sha256':hashlib.sha256(payload).hexdigest(),'mirrored':mirrored,'bytes':len(payload)}

def restore_backup(source,keyfile,destination):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    raw=private_bytes(source,MAX_BYTES+1024*1024);destination=Path(destination)
    if destination.exists() or destination.is_symlink():raise OpsRuntimeError('只恢复到全新目录，不覆盖现有服务')
    if not raw.startswith(MAGIC):raise OpsRuntimeError('备份格式不正确')
    pos=len(MAGIC)
    try:plain=AESGCM(key(keyfile)).decrypt(raw[pos:pos+12],raw[pos+12:],MAGIC)
    except Exception:raise OpsRuntimeError('备份认证失败；密钥不匹配或文件已被修改')
    with tempfile.TemporaryDirectory() as temp:
        with zipfile.ZipFile(io.BytesIO(plain)) as archive:
            infos=archive.infolist()
            if len(infos)>1004 or sum(i.file_size for i in infos)>MAX_BYTES:raise OpsRuntimeError('备份内容过大')
            names=set()
            for info in infos:
                p=Path(info.filename)
                if p.is_absolute() or '..' in p.parts or len(p.parts)<2 or p.parts[0] not in ('database','private') or info.is_dir() or info.filename in names or stat.S_ISLNK(info.external_attr>>16):raise OpsRuntimeError('备份包含无效路径')
                names.add(info.filename);target=Path(temp)/p;target.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
                exclusive(target,archive.read(info))
        database_admin.verify_backup(Path(temp)/'database/snapshot.sqlite3')
        destination.mkdir(mode=0o700,parents=True)
        report=database_admin.restore_database(Path(temp)/'database/snapshot.sqlite3',destination/'data')
        if (Path(temp)/'private').exists():shutil.copytree(Path(temp)/'private',destination/'private')
    return {'database_verified':True,'sessions_invalidated':report['invalidated_sessions'],'private_configuration_restored':(destination/'private').exists(),'started':False}

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):return None

def probes(config):
    """Short timeouts; probes contain no credentials or user/account information."""
    result={};folder=Path(config['backup_dir']);db=Path(config['database'])
    try:result['disk']=shutil.disk_usage(db.parent).free>=config.get('minimum_free_bytes',1024**3)
    except OSError:result['disk']=False
    try:
        archives=[p for p in folder.glob('chenglu-*.clbackup') if p.is_file() and not p.is_symlink()]
        latest=max(archives,key=lambda p:p.stat().st_mtime)
        result['backup_fresh']=time.time()-latest.stat().st_mtime<=config.get('backup_max_age_hours',26)*3600
        result['backup_mirror']=bool(config.get('mirror_dir') and (Path(config['mirror_dir'])/latest.name).is_file() and database_admin.file_hash(latest)==database_admin.file_hash(Path(config['mirror_dir'])/latest.name))
    except (OSError,ValueError):result['backup_fresh']=False;result['backup_mirror']=False
    health=config.get('health_url','')
    try:
        from urllib.parse import urlsplit
        url=urlsplit(health)
        if url.username or url.password or url.query or url.fragment or not (url.scheme=='https' or url.scheme=='http' and url.hostname=='127.0.0.1'):raise OpsRuntimeError('健康检查地址须为 HTTPS 或本机回环')
        with urllib.request.build_opener(NoRedirect).open(health,timeout=5) as response:result['website']=response.status==200 and json.loads(response.read(4096)).get('ok') is True
        if url.scheme=='https':
            with socket.create_connection((url.hostname,url.port or 443),timeout=5) as sock:
                with ssl.create_default_context().wrap_socket(sock,server_hostname=url.hostname) as conn:result['certificate']=ssl.cert_time_to_seconds(conn.getpeercert()['notAfter'])-time.time()>14*86400
        else:result['certificate']=False
    except Exception:result['website']=False;result['certificate']=False
    try:
        with database_admin.readonly(db) as c:
            result['upstream_tasks']=not bool(c.execute("SELECT 1 FROM upstream_tasks WHERE state NOT IN ('completed','cancelled') LIMIT 1").fetchone())
            result['membership_expiry']=not bool(c.execute("SELECT 1 FROM account_inventory WHERE status='assigned' AND expires_at<? LIMIT 1",(int(time.time())+3*86400,)).fetchone())
            result['network_expiry']=not bool(c.execute("SELECT 1 FROM order_components x JOIN orders o ON o.id=x.order_id WHERE x.kind='network' AND x.state='active' AND x.expires<? AND o.status IN ('paid','delivering','delivered','completed') AND NOT EXISTS(SELECT 1 FROM order_components n JOIN orders p ON p.id=n.order_id WHERE p.renewal_of=COALESCE(o.renewal_of,o.id) AND n.kind='network' AND n.state='active' AND n.expires>=? AND p.status IN ('paid','delivering','delivered','completed')) LIMIT 1",(int(time.time())+3*86400,int(time.time())+3*86400)).fetchone())
    except Exception:result['database_checks']=False
    # End-to-end traffic requires a probe running behind the customer's tunnel.
    result['line_probe_configured']=False
    return result

def check(config,send=False):
    folder=Path(config['state_dir']);folder.mkdir(mode=0o700,parents=True,exist_ok=True)
    checks=probes(config);statefile=folder/'health-state.json';prior={}
    if statefile.exists():prior=json.loads(private_bytes(statefile,1024*1024))
    events=[]
    for name,ok in checks.items():
        if prior.get(name) is not ok:events.append({'check':name,'state':'recovered' if ok else 'attention','at':int(time.time())})
    eventdir=folder/'alerts';eventdir.mkdir(mode=0o700,exist_ok=True)
    if events:exclusive(eventdir/(str(time.time_ns())+'.json'),json.dumps({'events':events},ensure_ascii=False).encode())
    temp=folder/('health-'+os.urandom(8).hex()+'.tmp');exclusive(temp,json.dumps(checks).encode());os.replace(temp,statefile)
    sent=0
    if send:
        import smtplib
        from email.message import EmailMessage
        smtp=config.get('alert_smtp',{});recipient=smtp.get('recipient','');sender=smtp.get('sender','')
        if not recipient or not sender or any(x in recipient+sender for x in '\r\n') or ',' in recipient:raise OpsRuntimeError('请配置单个告警收件人和发件人')
        for event in sorted(eventdir.glob('*.json'))[:20]:
            marker=Path(str(event)+'.sent')
            if marker.exists():continue
            content=private_bytes(event,1024*1024).decode();msg=EmailMessage();msg['Subject']='澄路运行检查';msg['From']=sender;msg['To']=recipient;msg.set_content(content)
            with smtplib.SMTP_SSL(smtp['host'],smtp.get('port',465),timeout=10,context=ssl.create_default_context()) as client:
                client.login(smtp['username'],private_bytes(smtp['password_file'],8192).decode().strip())
                if client.send_message(msg):raise OpsRuntimeError('告警投递未被服务器接受')
            exclusive(marker,b'accepted by SMTP; recipient delivery unverified\n');sent+=1
    return {'checks':checks,'new_events':len(events),'smtp_accepted':sent,'external_messages_sent':send and sent>0}

def reconcile(config):
    import service_lifecycle
    db=Path(config['database'])
    if not db.is_file():raise OpsRuntimeError('数据库不存在，不会创建空库')
    with sqlite3.connect(db) as c:
        c.row_factory=sqlite3.Row;c.execute('PRAGMA foreign_keys=ON');c.execute('BEGIN IMMEDIATE')
        return {'queued':service_lifecycle.reconcile_expired(c,db.parent),'vendor_actions':0}
