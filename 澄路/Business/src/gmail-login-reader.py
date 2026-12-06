"""Server-only Gmail adapter. Never prints credentials or unrelated messages."""
import sys,json,time,sqlite3
from pathlib import Path

def main():
    root=Path(sys.argv[1]).resolve();address=sys.argv[2];since=int(sys.argv[3])
    if not 0<=int(time.time())-since<=360:raise ValueError('stale request')
    sys.path.insert(0,str(root))
    import customer_login_mail
    from mailbox_codes import read_email,sender_options
    # An operator must have recorded this exact account as registered first.
    with sqlite3.connect((root/'.data/chenglu.sqlite3').as_uri()+'?mode=ro',uri=True) as c:
        row=c.execute("SELECT email FROM account_inventory WHERE email=? AND product_id='claude' AND status IN ('registered_pending_subscription','ready','assigned')",(address,)).fetchone()
    if not row:raise ValueError('account not registered')
    f,password,_=customer_login_mail.settings({'email':address,'product_id':'claude'})
    result=read_email(address,password,f.get('allowed_senders',{}).get('claude',[]),host='imap.gmail.com',login_address=f['login_address'],since=since,allow_claude_links=True,**sender_options(f,'claude'))
    print(json.dumps({'email':address,**{k:result[k] for k in ('code','login_url','received_at','display_until') if k in result}}))
if __name__=='__main__':
    try:main()
    except Exception:sys.exit('Automatic mail retrieval unavailable')
