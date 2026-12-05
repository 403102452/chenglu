"""Admin registration mailbox tools and owner-scoped official login entries."""
import time
import integration_config as config
from mailbox_codes import read_email,MailboxError
from operations import OpsError
LOGIN={'claude':'https://claude.ai/','gpt':'https://chatgpt.com/auth/login','antigravity':'https://accounts.google.com/','muse':'https://muse.ai/'}

def entitled(c,user,ident):
    row=c.execute('SELECT a.*,o.user_id,o.status AS order_status FROM account_inventory a JOIN orders o ON o.id=a.order_id WHERE a.id=? AND o.user_id=?',(ident,user['id'])).fetchone()
    if not row:raise OpsError('账号不存在',404)
    if row['status']!='assigned' or row['expires_at']<=int(time.time()) or row['order_status'] not in ('paid','delivering','delivered','completed'):
        raise OpsError('账号尚未交付、已到期、停用或正在退款',403)
    import service_lifecycle
    if service_lifecycle.blocked(c,row['order_id'],'membership'):raise OpsError('会员分项正在退款或已退回，账号领取已停止',403)
    return dict(row)

def login(c,user,ident,h):
    account=entitled(c,user,ident);url=LOGIN.get(account['product_id'])
    if not url:raise OpsError('该产品尚未配置官方入口',409)
    h.event_audit(c,user,'account_login_entry',ident)
    return {'account_id':ident,'email':account['email'],'login_url':url,'note':'使用已分配邮箱登录。打开官方页面不等于自动登录成功。'}

def registration_account(c,user,ident):
    if user['role']!='admin':raise OpsError('需要管理员权限',403)
    row=c.execute('SELECT * FROM account_inventory WHERE id=?',(ident,)).fetchone()
    if not row:raise OpsError('账号不存在',404)
    if row['status']!='platform_pending':raise OpsError('仅待注册且尚未交付的账号允许取件',409)
    return dict(row)

def retrieve(connect,user,ident):
    with connect() as c:account=registration_account(c,user,ident)
    cfg=config.load().get('pickup',{});data=cfg.get('accounts',{}).get(ident,{})
    forwarded=cfg.get('forwarded',{})
    try:
        if forwarded and account['email'].rsplit('@',1)[-1]==forwarded.get('domain'):
            mail=config.load().get('mail',{})
            if mail.get('provider')!='cloudflare' or mail.get('domain')!=forwarded.get('domain') or mail.get('forward_to','').lower()!=forwarded.get('login_address','').lower():raise OpsError('转发收件箱与 Cloudflare 配置不一致',409)
            if cfg.get('imap_host')!='imap.gmail.com' or not forwarded.get('password_file'):raise OpsError('请先接通 Gmail 程序收信权限',409)
            senders=forwarded.get('allowed_senders',{}).get(account['product_id'],[])
            from mailbox_codes import sender_options
            result=read_email(account['email'],config.secret(forwarded['password_file']),senders,cfg['imap_host'],login_address=forwarded['login_address'],since=account['created_at'],allow_claude_links=account['product_id']=='claude',**sender_options(forwarded,account['product_id']))
        else:
            if data.get('email','').lower()!=account['email'].lower() or not data.get('imap_password_file'):raise OpsError('尚未配置此邮箱的注册验证码读取凭据',409)
            result=read_email(account['email'],config.secret(data['imap_password_file']),data.get('allowed_senders',[]),cfg.get('imap_host',''))
    except MailboxError as e:raise OpsError(str(e),e.status)
    with connect() as c:
        current=registration_account(c,user,ident)
        if any(current[k]!=account[k] for k in ('version','email','order_id')) or not c.execute('SELECT 1 FROM sessions WHERE token_hash=? AND expires_at>?',(user['token_hash'],int(time.time()))).fetchone():
            raise OpsError('管理会话或账号状态已变化，请重新登录核对',403)
        c.execute('INSERT INTO audit(actor_id,action,target,created_at) VALUES(?,?,?,?)',(user['id'],'registration_code_read',ident,int(time.time())))
    return dict(result,account_id=ident,server_time=int(time.time()))
