"""Device mail only: bounded Gmail metadata discovery, at most 15 PEEK bodies.

The generic OTP reader remains unchanged. No body, credential or link is logged.
"""
import hashlib,imaplib,re,time
import mailbox_codes
from mailbox_codes import MailboxError

MAX_BYTES=128*1024

def metadata(record):
    raw=record[0] if isinstance(record,tuple) and len(record)==2 else record
    if not isinstance(raw,bytes):return None
    size=re.search(rb'RFC822.SIZE (\d+)',raw)
    ident=re.search(rb'X-GM-MSGID ([1-9]\d{0,19})(?=[\s)])',raw)
    date=imaplib.Internaldate2tuple(raw)
    if not size or not ident or not date or int(size[1])>MAX_BYTES:return None
    return ident[1],int(time.mktime(date)),int(size[1])

def read_links(address,login,password,senders,profile,created,kind,consumed,stamp,extractor):
    if not re.fullmatch(r'[A-Za-z0-9._+%-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}',address):raise MailboxError('库存邮箱地址无效')
    mail=None;deadline=time.monotonic()+12;candidates={};matches=[];queried=False
    try:
        mail=mailbox_codes.verified_imap('imap.gmail.com',login,password,timeout=4)
        # All Mail excludes Spam; deduplicate cross-folder messages by Gmail's
        # stable ID before selecting the newest bodies. At most 45 metadata
        # records (3 folders x 15), and at most 15 message bodies in total.
        for folder in mailbox_codes.gmail_folders(mail)[:3]:
            if time.monotonic()>deadline:break
            status,_=mail.select(folder,readonly=True)
            if status!='OK':continue
            status,items=mail.uid('search',None,'SINCE',time.strftime('%d-%b-%Y',time.gmtime(created-5)),
                'OR','TO','"'+address+'"','HEADER','X-Original-To','"'+address+'"')
            if status!='OK':continue
            queried=True
            uids=items[0].split() if items and isinstance(items[0],bytes) else []
            for uid in list(reversed(uids))[:15]:
                if time.monotonic()>deadline:break
                if not re.fullmatch(rb'[1-9]\d{0,19}',uid):continue
                status,records=mail.uid('fetch',uid,'(INTERNALDATE RFC822.SIZE X-GM-MSGID)')
                if status!='OK':continue
                for record in records or []:
                    info=metadata(record)
                    if info and created-5<=info[1]<=stamp+5:candidates.setdefault(info[0],(info,folder,uid))
        if not queried:raise MailboxError('登录邮箱查询暂不可用')
        newest=sorted(candidates.values(),key=lambda row:(row[0][1],int(row[0][0])),reverse=True)[:15]
        current=None
        for info,folder,uid in newest:
            if time.monotonic()>deadline:break
            if current!=folder:
                status,_=mail.select(folder,readonly=True)
                if status!='OK':continue
                current=folder
            status,records=mail.uid('fetch',uid,'(INTERNALDATE RFC822.SIZE X-GM-MSGID BODY.PEEK[]<0.131073>)')
            if status!='OK':continue
            for record in records or []:
                if not isinstance(record,tuple) or len(record)!=2 or metadata(record)!=info:continue
                raw=record[1]
                if not isinstance(raw,bytes) or len(raw)!=info[2] or len(raw)>MAX_BYTES:continue
                result=extractor(raw,address,senders,kind,forwarded_to=login,sender_profile=profile)
                if not result:continue
                # Message-ID replay protection plus the old account/URL digest
                # preserve rejection of re-forwarded links and pre-upgrade use.
                link_digest=hashlib.sha256((address.lower()+'\n'+result['url']).encode()).hexdigest()
                digests=[result['messageDigest'],link_digest]
                if any(d in consumed for d in digests):continue
                result['replayDigests']=[link_digest]
                matches.append((info[1],int(info[0]),result))
        return max(matches,key=lambda row:row[:2])[2] if matches else None
    except (imaplib.IMAP4.error,OSError,ValueError):raise MailboxError('登录邮箱查询未完成，请稍后重试')
    finally:
        if mail:
            try:mail.logout()
            except Exception:pass
