import AppKit
import WebKit

private final class LoginNoRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
}

@MainActor final class AccountLoginWindow:NSWindowController,WKNavigationDelegate,NSWindowDelegate {
    private static var activeWindows=[String:AccountLoginWindow]()
    private var registryKey:String?
    static func open(origin:URL,ticket:String,accountID:String){
        let key=origin.absoluteString+"/"+accountID
        if let previous=activeWindows[key]{previous.stop();previous.close()}
        let controller=AccountLoginWindow(origin:origin);controller.registryKey=key
        activeWindows[key]=controller;controller.start(ticket:ticket)
    }
    private let origin:URL
    private let web:WKWebView
    private let card=AccountLoginMailCard()
    private var webBelowCard:NSLayoutConstraint!
    private var webAtTop:NSLayoutConstraint!
    private var token="",email="",emailLogin=false,submitted=false,ready=false,ended=false
    private var deadline=Date(),lastLease=Date.distantPast,lastMail=Date.distantPast,lastMailValue=""
    private var loop:Task<Void,Never>?
    private var pendingMail:AccountLoginMail?
    private var currentState="wait",lastAttemptedMail=""
    private var fetchingMail=false,applyingMail=false,waitingVerification=false
    private var protectionGeneration:String?
    private var mailIssue:String?
    private let session:URLSession
    init(origin:URL){
        self.origin=origin
        let cfg=WKWebViewConfiguration();cfg.websiteDataStore = .nonPersistent()
        web=WKWebView(frame:.zero,configuration:cfg)
        let network=URLSessionConfiguration.ephemeral;network.httpCookieStorage=nil;network.httpShouldSetCookies=false;network.urlCache=nil;network.timeoutIntervalForRequest=20
        session=URLSession(configuration:network,delegate:LoginNoRedirect(),delegateQueue:nil)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1100,height:760),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window.title="澄路 · 我的账号";window.isReleasedWhenClosed=false
        super.init(window:window);window.delegate=self;web.navigationDelegate=self
        let root=NSView();window.contentView=root
        for view in [card,web]{view.translatesAutoresizingMaskIntoConstraints=false;root.addSubview(view)}
        webBelowCard=web.topAnchor.constraint(equalTo:card.bottomAnchor)
        webAtTop=web.topAnchor.constraint(equalTo:root.topAnchor)
        NSLayoutConstraint.activate([card.leadingAnchor.constraint(equalTo:root.leadingAnchor),card.trailingAnchor.constraint(equalTo:root.trailingAnchor),card.topAnchor.constraint(equalTo:root.topAnchor),web.leadingAnchor.constraint(equalTo:root.leadingAnchor),web.trailingAnchor.constraint(equalTo:root.trailingAnchor),web.bottomAnchor.constraint(equalTo:root.bottomAnchor),webBelowCard])
        card.setContentHuggingPriority(.defaultHigh,for:.vertical)
        card.onContinue={ [weak self] in Task { @MainActor in await self?.continueFromCard() } }
        card.onRefresh={ [weak self] in Task { @MainActor in await self?.refreshFromCard() } }
        web.isHidden=true;window.minSize=NSSize(width:700,height:560);window.center()
    }
    required init?(coder:NSCoder){fatalError("init(coder:) is not supported")}
    private func request(_ action:String,_ data:[String:Any]=[:]) async throws->[String:Any] {
        var req=URLRequest(url:origin.appendingPathComponent("api/client/account-login/"+action));req.httpMethod="POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        if !token.isEmpty{req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")}
        req.httpBody=try JSONSerialization.data(withJSONObject:data)
        let (bytes,response)=try await session.data(for:req)
        guard let http=response as? HTTPURLResponse,http.statusCode==200,bytes.count<=65536,let result=try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else{throw ChengluError.message("账号服务暂不可用")}
        return result
    }
    func start(ticket:String) {
        guard AccountLoginPolicy.capability(ticket) else{return}
        showWindow(nil)
        loop=Task { @MainActor [weak self] in
            guard let self else{return}
            do {
                try await self.checkProtection()
                let result=try await self.request("claim",["ticket":ticket])
                guard let token=result["access_token"] as? String,AccountLoginPolicy.capability(token),result["product_id"] as? String=="claude",let email=result["email"] as? String,email.contains("@"),email.count<=254 else{throw ChengluError.message("账号资料不可用")}
                guard !self.ended else{return}
                self.token=token;self.email=email;self.emailLogin=result["email_login"] as? Bool ?? false
                guard let expiry=result["expires_at"] as? Double else{throw ChengluError.message("登录授权无效")}
                self.deadline=min(Date().addingTimeInterval(270),Date(timeIntervalSince1970:expiry))
                if let key=result["session_key"] as? String,!key.isEmpty {
                    guard key.count<=4096,!key.contains("\n"),!key.contains("\r"),let cookie=HTTPCookie(properties:[.domain:"claude.ai",.path:"/",.name:"sessionKey",.value:key,.secure:"TRUE",HTTPCookiePropertyKey("HttpOnly"):"TRUE"]) else{throw ChengluError.message("会话资料不可用")}
                    await self.web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
                }
                guard !self.ended else{return}
                try await self.checkProtection()
                self.card.render(email:email,status:"正在登录 Claude",detail:"先尝试现有登录状态；如需邮件验证，将自动在此窗口完成。")
                self.web.load(URLRequest(url:URL(string:"https://claude.ai/new")!))
                while !Task.isCancelled && !self.ended {
                    try await self.step()
                    try await Task.sleep(nanoseconds:2_000_000_000)
                }
            }catch {
                if !self.ended {await self.fail("login_unavailable")}
            }
        }
    }
    private func checkProtection() async throws {
        let status=try await ProtectionBridge.status()
        guard ClaudeAccessPolicy.permits(status,uid:getuid()),protectionGeneration==nil || protectionGeneration==status.generation else{throw ChengluError.message("网络防护尚未就绪")}
        protectionGeneration=status.generation
    }
    private func evaluate(code:String="",submit:Bool=false) async throws->String {
        try await checkProtection()
        guard let url=web.url,AccountLoginPolicy.navigation(url) else{return "wait"}
        return try await web.evaluateJavaScript(AccountLoginPolicy.script(email:email,code:code,submitEmail:submit,verifiedSession:ready)) as? String ?? "wait"
    }
    private func step() async throws {
        try await checkProtection()
        if let mail=pendingMail,!mail.isValid(){pendingMail=nil;renderMailCard()}
        if Date().timeIntervalSince(lastLease)>10 {
            do {try await checkProtection();_ = try await request("status");lastLease=Date()}
            catch {await fail("access_changed");return}
        }
        if ready{
            let current=try await evaluate()
            if current=="login_required"{await fail("login_unavailable")}
            else if current=="verification"{await fail("verification_required")}
            return
        }
        guard Date()<deadline else{await fail(waitingVerification ? "verification_required":"identity_unverified");return}
        guard !web.isLoading,!applyingMail else{return}
        let state=try await evaluate()
        currentState=state
        guard !ended else{return}
        switch state {
        case "ready":
            _ = try await request("report",["state":"ready","verified_email":email])
            guard !ended else{return};ready=true;pendingMail=nil;lastMailValue="";lastAttemptedMail="";showCard(false);web.isHidden=false
        case "verification":
            waitingVerification=true;pendingMail=nil
            web.isHidden=false
            card.render(email:email,status:"需要进一步验证",detail:"请查看下方官方提示。人机验证可在此窗口完成；若要求证件或身份验证，请由账号本人处理。验证不会被视为登录成功。")
        case "identity_other":await fail("identity_unverified")
        case "email":
            waitingVerification=false
            guard emailLogin else{await fail("login_unavailable");return}
            card.render(email:email,status:"正在请求登录邮件",detail:"使用当前分配的账号登录；无需打开 Gmail。")
            if !submitted{let result=try await evaluate(submit:true);submitted=result=="email_submitted";web.isHidden=submitted}
        case "otp","mail":
            waitingVerification=false
            guard emailLogin else{await fail("mail_unavailable");return}
            renderMailCard()
            await fetchMail()
        default:break
        }
    }
    private func renderMailCard(note:String?=nil){
        guard !ended,!ready,!waitingVerification else{return}
        let mail=pendingMail
        let explanation=mail == nil ? "正在自动完成登录验证，请稍候。" : "已收到验证信息，正在自动完成登录。"
        card.render(email:email,status:mail==nil ? "正在登录 Claude":"正在完成验证",detail:note ?? mailIssue ?? explanation)
    }
    private func fetchMail() async {
        guard !ended,!ready,!waitingVerification,!fetchingMail,!applyingMail,emailLogin,["otp","mail"].contains(currentState),Date()<deadline,Date().timeIntervalSince(lastMail)>=6 else{return}
        fetchingMail=true;lastMail=Date();renderMailCard()
        defer{fetchingMail=false;renderMailCard()}
        do {
            let result=try await request("mail")
            guard !ended,!ready,!waitingVerification else{return}
            mailIssue=nil
            guard let mail=AccountLoginMail(payload:result,email:email,leaseExpiry:deadline) else{return}
            pendingMail=mail
            if mail.identity != lastAttemptedMail {
                lastAttemptedMail=mail.identity
                await applyMail(mail)
            }
        }catch {
            // Keep the same bounded login attempt; never expose response bodies or secrets.
            mailIssue="登录验证暂未完成，系统会继续检查；持续失败时请联系商家。"
        }
    }
    private func applyMail(_ mail:AccountLoginMail) async {
        guard !ended,!ready,!applyingMail,!waitingVerification,mail.isValid(),Date()<deadline else{return}
        applyingMail=true;renderMailCard()
        defer{applyingMail=false;renderMailCard()}
        do {
            try await checkProtection();_ = try await request("status")
            guard !ended,!ready,mail.isValid(),Date()<deadline,let url=web.url,AccountLoginPolicy.navigation(url) else{return}
            let state=try await evaluate()
            guard ["otp","mail"].contains(state) else{mailIssue="官方页面正在切换或需要其他操作。请等待自动检查，不要在其他浏览器重复打开登录链接。";return}
            mailIssue=nil
            if let code=mail.code,state=="otp" {
                web.isHidden=true
                if try await evaluate(code:code)=="code_submitted"{lastMailValue=mail.identity}
                else{web.isHidden=false}
            }else if let link=mail.link {
                try await checkProtection()
                guard !ended,mail.isValid(),Date()<deadline else{return}
                lastMailValue=mail.identity
                web.isHidden=true
                web.load(URLRequest(url:link))
            }
        }catch {await fail("access_changed")}
    }
    private func continueFromCard() async {
        guard !fetchingMail,let mail=pendingMail else{return}
        guard mail.isValid() else{pendingMail=nil;renderMailCard(note:"本次邮件展示已过期，请检查新邮件；如登录链接失效，请在官方页面重新请求。");return}
        await applyMail(mail)
    }
    private func refreshFromCard() async {await fetchMail()}
    private func showCard(_ visible:Bool){
        card.isHidden = !visible
        webBelowCard.isActive=false;webAtTop.isActive=false
        if visible{webBelowCard.isActive=true}else{webAtTop.isActive=true}
    }
    private func clear(){web.stopLoading();web.isHidden=true;web.loadHTMLString("",baseURL:nil);web.configuration.websiteDataStore.removeData(ofTypes:WKWebsiteDataStore.allWebsiteDataTypes(),modifiedSince:.distantPast){};pendingMail=nil;lastMailValue="";lastAttemptedMail="";email=""}
    private func fail(_ reason:String) async {
        guard !ended else{return};ended=true;clear();showCard(true)
        let detail:String
        switch reason {
        case "verification_required":detail="Claude 要求进一步验证，请由账号本人完成后，返回“我的账号”重新登录。"
        case "access_changed":detail="本次登录授权已失效或网络防护不可用。请检查账号权限和网络状态，再返回“我的账号”重新登录。"
        case "mail_unavailable":detail="该账号尚未接通邮件登录，请联系商家准备登录资料。"
        default:detail="本次登录未完成。请关闭此窗口，返回“我的账号”重试；重复失败时联系商家。"
        }
        card.render(email:"",status:"登录尚未完成",detail:detail)
        _ = try? await request("report",["state":"needs_operator","reason":reason]);token="";session.invalidateAndCancel()
    }
    func stop(){
        guard !ended else{return};ended=true;loop?.cancel();clear()
        Task { @MainActor in _ = try? await self.request("report",["state":"cancelled","reason":"cancelled"]);self.token="";self.session.invalidateAndCancel() }
    }
    func windowWillClose(_ notification:Notification){
        stop()
        if let key=registryKey,Self.activeWindows[key] === self{Self.activeWindows.removeValue(forKey:key)}
    }
    func webView(_ webView:WKWebView,didStartProvisionalNavigation navigation:WKNavigation!){if !ready{web.isHidden=true}}
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        guard let url=action.request.url else{decisionHandler(.cancel);return}
        if !ended,action.targetFrame?.isMainFrame != false,url.host=="portal.anthropic.com" {
            card.render(email:email,status:"需要账号本人完成身份验证",detail:"此账号需要在 Anthropic 官方验证门户完成身份验证，请联系账号提供方处理后重新登录。邮件登录不能代替身份验证。")
        }
        let allowedChallenge=action.targetFrame?.isMainFrame==false && web.url.map(AccountLoginPolicy.navigation)==true && AccountLoginPolicy.challengeFrame(url)
        decisionHandler(!ended && (AccountLoginPolicy.navigation(url) || allowedChallenge) ? .allow:.cancel)
    }
}
