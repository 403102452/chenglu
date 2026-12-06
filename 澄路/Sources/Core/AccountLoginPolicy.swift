import Foundation

/// Only the customer's owned account enters a non-persistent, isolated login window.
enum AccountLoginPolicy {
    static func deadline(expiry:Double,now:Date=Date())->Date? {
        guard expiry.isFinite,expiry>now.timeIntervalSince1970 else{return nil}
        return min(now.addingTimeInterval(270),Date(timeIntervalSince1970:expiry))
    }
    static func accountID(_ value:String)->Bool { value.range(of:"^A[0-9a-f]{16}$",options:.regularExpression) != nil }
    static func capability(_ value:String)->Bool { value.range(of:"^[A-Za-z0-9_-]{40,100}$",options:.regularExpression) != nil }
    static func navigation(_ url:URL)->Bool {
        url.scheme=="https" && url.host=="claude.ai" && (url.port==nil || url.port==443) && url.user==nil && url.password==nil
    }
    static func mailLink(_ url:URL)->Bool {
        navigation(url) && ["/magic-link","/login","/auth/verify","/auth/callback"].contains(url.path) && (url.query != nil || url.fragment != nil) && url.absoluteString.count<=8192
    }
    static func challengeFrame(_ url:URL)->Bool {
        url.scheme=="https" && url.host=="newassets.hcaptcha.com" && url.path.hasPrefix("/captcha/") && (url.port==nil || url.port==443) && url.user==nil && url.password==nil
    }
    static func script(email:String,code:String="",submitEmail:Bool=false,verifiedSession:Bool=false)->String {
        let data=try! JSONSerialization.data(withJSONObject:["email":email,"code":code,"submitEmail":submitEmail,"verifiedSession":verifiedSession])
        return "(()=>{const input="+String(data:data,encoding:.utf8)!+";return "+automation+";})()"
    }
    // No codes, page contents or cookies are returned to the portal or logs. Unknown UI fails closed.
    static let automation = #"""
    (()=>{
      const visible=e=>!!e&&e.getClientRects().length>0&&getComputedStyle(e).visibility!=='hidden';
      const body=document.body?.innerText||'';
      if([...document.querySelectorAll('iframe[src]')].some(e=>visible(e)&&/hcaptcha\.com\/captcha\/.*frame=challenge/.test(e.src)))return 'verification';
      if(/unable to verify your browser|无法验证您的浏览器|verify you are human|确认您是真人|security verification|additional verification required/i.test(body))return 'verification';
      if(/您的账户无法使用\s*Claude\s*的回复|在您完成账户验证之前|your account can.t receive replies|complete.{0,30}(identity|account) verification|account.{0,20}(suspended|disabled|deactivated)/i.test(body))return 'verification';
      if([...document.querySelectorAll('a[href]')].some(e=>{if(!visible(e))return false;try{const u=new URL(e.href);return u.protocol==='https:'&&u.hostname==='portal.anthropic.com'&&/^\/verify(?:\/|$)/.test(u.pathname);}catch{return false;}}))return 'verification';
      if(input.verifiedSession){return [...document.querySelectorAll('input[type=email],input[autocomplete="one-time-code"],input[name="code"]')].some(visible)?'login_required':'active';}
      if(/accept.{0,20}(terms|policy)|同意.{0,12}(条款|政策)/i.test(body)&&!document.querySelector('input[type=email]'))return 'verification';
      const composer=[...document.querySelectorAll('[contenteditable=true][role=textbox],textarea[placeholder]')].some(e=>visible(e)&&!/code|验证码|email|邮箱/i.test(e.getAttribute('placeholder')||''));
      const menus=[...document.querySelectorAll('[data-testid="user-menu"],[data-testid="account-menu"],[role="menu"],[aria-label="Account"],[aria-label="账户"],[aria-label="帐户"]')].filter(visible);
      const identity=menus.flatMap(e=>(e.innerText||'').match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi)||[]).map(x=>x.toLowerCase());
      if(composer&&identity.length){return identity.includes(input.email.toLowerCase())?'ready':'identity_other';}
      if(composer){
        const buttons=[...document.querySelectorAll('button')].filter(e=>{if(!visible(e))return false;const label=e.getAttribute('aria-label')||e.innerText||'';return /^(user menu|account menu|用户菜单|账户菜单)$/i.test(label)||(['user-menu','account-menu'].includes(e.getAttribute('data-testid')))||((e.closest('aside,nav,[aria-label="侧边栏"],[aria-label="Sidebar"]'))&&e.getAttribute('aria-haspopup')==='menu'&&/\b(Free|Pro|Max|Team|Enterprise)\b/i.test(label));});
        if(buttons.length===1&&buttons[0].getAttribute('aria-expanded')!=='true')buttons[0].click();
        return 'identity_pending';
      }
      const otp=[...document.querySelectorAll('input[autocomplete="one-time-code"],input[name="code"],input[placeholder="输入验证码"]')].filter(visible);
      const emails=[...document.querySelectorAll('input[type=email]')].filter(visible);
      function fill(e,value){const setter=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set;setter.call(e,value);e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));}
      function submit(e){const f=e.closest('form');let buttons=f?[...f.querySelectorAll('button[type=submit],input[type=submit]')].filter(b=>visible(b)&&!b.disabled):[];if(!buttons.length){buttons=[...document.querySelectorAll('button')].filter(b=>visible(b)&&!b.disabled&&/^(使用电子邮箱继续|验证邮箱地址|Continue with email|Verify email address|Verify email)$/i.test((b.innerText||'').trim()));}if(buttons.length!==1)return false;buttons[0].click();return true;}
      if(otp.length===1){if(/^\d{6}$/.test(input.code)){fill(otp[0],input.code);return submit(otp[0])?'code_submitted':'wait';}return 'otp';}
      if(emails.length===1){if(input.submitEmail){fill(emails[0],input.email);return submit(emails[0])?'email_submitted':'wait';}return 'email';}
      if(/check your (email|inbox)|sent.{0,30}(email|link)|查看.{0,10}邮箱|检查.{0,10}邮箱|点击发送至以下邮箱地址的链接|收件箱中没有收到邮件/i.test(body))return 'mail';
      return 'wait';
    })()
    """#
}

/// A short-lived, recipient-bound receipt; never persisted or sent to the clipboard.
struct AccountLoginMail {
    let code:String?
    let link:URL?
    let expiresAt:Date
    var identity:String {code ?? link?.absoluteString ?? ""}
    init?(payload:[String:Any],email:String,now:Date=Date(),leaseExpiry:Date){
        guard payload["email"] as? String == email,
              let stamp=payload["display_until"] as? Double,stamp.isFinite else{return nil}
        let expires=min(Date(timeIntervalSince1970:stamp),min(now.addingTimeInterval(60),leaseExpiry))
        guard expires>now else{return nil}
        let rawCode=payload["code"] as? String
        let rawLink=payload["login_url"] as? String
        guard (rawCode != nil) != (rawLink != nil) else{return nil}
        if let value=rawCode {
            guard value.range(of:"^[0-9]{6}$",options:.regularExpression) != nil else{return nil}
            code=value;link=nil
        }else{
            guard let raw=rawLink,let url=URL(string:raw),AccountLoginPolicy.mailLink(url) else{return nil}
            code=nil;link=url
        }
        expiresAt=expires
    }
    func isValid(at now:Date=Date())->Bool {now<expiresAt}
}
