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
    private var watchdog:Task<Void,Never>?
    private var stageStarted=Date()
    private var pendingMail:AccountLoginMail?
    private var currentState="wait",lastAttemptedMail=""
    private var fetchingMail=false,applyingMail=false,waitingVerification=false
    private var protectionGeneration:String?
    private var mailIssue:String?
    private let session:URLSession
    private let requestOverride:((String,[String:Any])async throws->[String:Any])?
    private let protectionStatus:()async throws->GuardStatus
    private let loadInitialPage:@MainActor (WKWebView)->Void
    private let waitLimit:TimeInterval
    init(origin:URL,requestOverride:((String,[String:Any])async throws->[String:Any])?=nil,
         protectionStatus:@escaping()async throws->GuardStatus={try await ProtectionBridge.status()},
         loadInitialPage:@escaping @MainActor (WKWebView)->Void={$0.load(URLRequest(url:URL(string:"https://claude.ai/new")!))},
         waitLimit:TimeInterval=270){
        self.origin=origin
        self.requestOverride=requestOverride;self.protectionStatus=protectionStatus;self.loadInitialPage=loadInitialPage
        self.waitLimit=waitLimit.isFinite && waitLimit>0 ? min(waitLimit,270):270
        let cfg=WKWebViewConfiguration();cfg.websiteDataStore = .nonPersistent()
        web=WKWebView(frame:.zero,configuration:cfg)
        let network=URLSessionConfiguration.ephemeral;network.httpCookieStorage=nil;network.httpShouldSetCookies=false;network.urlCache=nil;network.timeoutIntervalForRequest=30;network.timeoutIntervalForResource=35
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
        card.onReload={ [weak self] in Task { @MainActor in await self?.reloadPage() } }
        card.onClose={ [weak self] in self?.close() }
        web.isHidden=true;window.minSize=NSSize(width:700,height:560);window.center()
    }
    required init?(coder:NSCoder){fatalError("init(coder:) is not supported")}
    private func request(_ action:String,_ data:[String:Any]=[:]) async throws->[String:Any] {
        if let requestOverride{return try await requestOverride(action,data)}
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
        deadline=Date().addingTimeInterval(waitLimit);stageStarted=Date()
        card.render(email:"",status:"正在准备网页登录",detail:"正在核验授权。此窗口与 Claude 桌面端的登录状态独立。",remaining:remaining)
        watchdog=Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do{try await Task.sleep(nanoseconds:1_000_000_000)}catch{return}
                guard let self,!self.ended,!self.ready else{return}
                guard Date()<self.deadline else{await self.fail(self.waitingVerification ? "verification_required":"login_timeout");return}
                self.renderProgress()
            }
        }
        loop=Task { @MainActor [weak self] in
            guard let self else{return}
            do {
                try await self.checkProtection()
                let result=try await self.request("claim",["ticket":ticket])
                guard let token=result["access_token"] as? String,AccountLoginPolicy.capability(token),result["product_id"] as? String=="claude",let email=result["email"] as? String,email.contains("@"),email.count<=254 else{throw ChengluError.message("账号资料不可用")}
                guard !self.ended else{return}
                self.token=token;self.email=email;self.emailLogin=result["email_login"] as? Bool ?? false
                guard let expiry=result["expires_at"] as? Double,let deadline=AccountLoginPolicy.deadline(expiry:expiry) else{throw ChengluError.message("登录授权无效")}
                self.deadline=min(self.deadline,deadline)
                if let key=result["session_key"] as? String,!key.isEmpty {
                    guard key.count<=4096,!key.contains("\n"),!key.contains("\r"),let cookie=HTTPCookie(properties:[.domain:"claude.ai",.path:"/",.name:"sessionKey",.value:key,.secure:"TRUE",HTTPCookiePropertyKey("HttpOnly"):"TRUE"]) else{throw ChengluError.message("会话资料不可用")}
                    await self.web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
                }
                guard !self.ended else{return}
                try await self.checkProtection()
                self.card.render(email:email,status:"正在加载官方登录页",detail:"正在此独立网页窗口验证账号；不会读取或替换桌面端已有登录。",remaining:self.remaining,canReload:true)
                self.web.isHidden=false
                self.loadInitialPage(self.web)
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
        let status=try await protectionStatus()
        guard !ended,!Task.isCancelled,ClaudeAccessPolicy.permits(status,uid:getuid()),protectionGeneration==nil || protectionGeneration==status.generation else{throw ChengluError.message("网络防护尚未就绪")}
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
        guard Date()<deadline else{await fail(waitingVerification ? "verification_required":"login_timeout");return}
        guard !web.isLoading,!applyingMail else{return}
        let state=try await evaluate()
        if currentState != state{stageStarted=Date()};currentState=state
        guard !ended else{return}
        switch state {
        case "ready":
            _ = try await request("report",["state":"ready","verified_email":email])
            guard !ended else{return};ready=true;watchdog?.cancel();pendingMail=nil;lastMailValue="";lastAttemptedMail="";showCard(false);web.isHidden=false
        case "verification":
            waitingVerification=true;pendingMail=nil
            web.isHidden=false
            card.render(email:email,status:"需要进一步验证",detail:"请查看下方官方提示。人机验证可在此窗口完成；若要求证件或身份验证，请由账号本人处理。验证不会被视为登录成功。",remaining:remaining)
        case "identity_other":await fail("identity_unverified")
        case "email":
            waitingVerification=false
            guard emailLogin else{await fail("login_unavailable");return}
            card.render(email:email,status:"正在请求登录邮件",detail:"使用当前分配的账号登录；请留意下方官方页面是否要求进一步操作。",remaining:remaining,canReload:true)
            if !submitted{let result=try await evaluate(submit:true);submitted=result=="email_submitted"}
        case "otp","mail":
            waitingVerification=false
            guard emailLogin else{await fail("mail_unavailable");return}
            renderMailCard()
            await fetchMail()
        default:break
        }
    }
    private var remaining:Int {max(0,Int(deadline.timeIntervalSinceNow))}
    private func renderProgress(){
        guard !ended,!ready,!waitingVerification else{return}
        if ["otp","mail"].contains(currentState){renderMailCard();return}
        let stalled=Date().timeIntervalSince(stageStarted)>=30
        if token.isEmpty {
            card.render(email:"",status:stalled ? "授权服务响应较慢":"正在核验账号授权",detail:"尚未打开官方登录页。正在等待账号服务响应；超时会停止，可返回我的账号重试。",remaining:remaining)
            return
        }
        card.render(email:email,status:stalled ? "登录等待较久":"正在处理官方登录页",
            detail:stalled ? "自动识别或页面响应尚未完成。请查看下方官方页面，可手动继续或重新加载；也可返回我的账号打开已登录的桌面端。" : "正在检查页面与账号状态。此窗口不沿用 Claude 桌面端登录；官方页面显示在下方。",
            busy:applyingMail,remaining:remaining,canReload:!token.isEmpty)
    }
    private func reloadPage()async {
        guard !ended,!ready,!applyingMail,Date()<deadline else{return}
        do{try await checkProtection();guard !ended,Date()<deadline else{return}
            submitted=false;stageStarted=Date();web.isHidden=false
            if let url=web.url,AccountLoginPolicy.navigation(url){web.reload()}
            else{web.load(URLRequest(url:URL(string:"https://claude.ai/login")!))}
        }catch{await fail("access_changed")}
    }
    private func renderMailCard(note:String?=nil){
        guard !ended,!ready,!waitingVerification else{return}
        let mail=pendingMail
        let explanation=mail == nil ? "已进入邮件验证步骤，正在检查本次登录邮件。可点击“检查新邮件”，或在下方查看官方页面提示。" : "已收到验证信息，正在自动提交；若未继续，可点击“继续登录”重试。"
        card.render(email:email,status:mail==nil ? "正在等待登录邮件":"正在完成邮件验证",detail:note ?? mailIssue ?? explanation,mail:mail,canRefresh:emailLogin,busy:fetchingMail || applyingMail,remaining:remaining,canReload:true)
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
                web.isHidden=false
                if try await evaluate(code:code)=="code_submitted"{lastMailValue=mail.identity;lastAttemptedMail=mail.identity}
                else{web.isHidden=false}
            }else if let link=mail.link {
                try await checkProtection()
                guard !ended,mail.isValid(),Date()<deadline else{return}
                lastMailValue=mail.identity;lastAttemptedMail=mail.identity
                web.isHidden=false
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
        guard !ended else{return};ended=true;watchdog?.cancel();loop?.cancel();clear();showCard(true)
        let detail:String
        switch reason {
        case "verification_required":detail="Claude 要求进一步验证，请由账号本人完成后，返回“我的账号”重新登录。"
        case "access_changed":detail="本次登录授权已失效或网络防护不可用。请检查账号权限和网络状态，再返回“我的账号”重新登录。"
        case "mail_unavailable":detail="该账号尚未接通邮件登录，请联系商家准备登录资料。"
        case "login_timeout":detail="本次网页登录等待已超时，已停止自动操作。请返回我的账号重试；若桌面端已登录，直接点击“一键打开 Claude”即可。"
        case "page_load_failed":detail="Claude 官方页面加载失败。请检查网络防护及网站连通性，再返回重试；已有桌面端登录可直接使用。"
        default:detail="本次登录未完成。请关闭此窗口，返回“我的账号”重试；重复失败时联系商家。"
        }
        card.render(email:"",status:"登录尚未完成",detail:detail)
        _ = try? await request("report",["state":"needs_operator","reason":reason]);token="";session.invalidateAndCancel()
    }
    func stop(){
        guard !ended else{return};ended=true;watchdog?.cancel();loop?.cancel();clear()
        Task { @MainActor in _ = try? await self.request("report",["state":"cancelled","reason":"cancelled"]);self.token="";self.session.invalidateAndCancel() }
    }
    func windowWillClose(_ notification:Notification){
        stop()
        if let key=registryKey,Self.activeWindows[key] === self{Self.activeWindows.removeValue(forKey:key)}
    }
    func webView(_ webView:WKWebView,didStartProvisionalNavigation navigation:WKNavigation!){if !ended{web.isHidden=false}}
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){navigationFailed(error)}
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error){navigationFailed(error)}
    private func navigationFailed(_ error:Error){
        guard !ended,(error as NSError).code != NSURLErrorCancelled else{return}
        Task { @MainActor in await fail("page_load_failed") }
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView){Task { @MainActor in await fail("page_load_failed") }}
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        guard let url=action.request.url else{decisionHandler(.cancel);return}
        if !ended,action.targetFrame?.isMainFrame != false,url.host=="portal.anthropic.com" {
            card.render(email:email,status:"需要账号本人完成身份验证",detail:"此账号需要在 Anthropic 官方验证门户完成身份验证，请联系账号提供方处理后重新登录。邮件登录不能代替身份验证。")
        }
        let allowedChallenge=action.targetFrame?.isMainFrame==false && web.url.map(AccountLoginPolicy.navigation)==true && AccountLoginPolicy.challengeFrame(url)
        decisionHandler(!ended && (AccountLoginPolicy.navigation(url) || allowedChallenge) ? .allow:.cancel)
    }
}
