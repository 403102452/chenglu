import Foundation
import AppKit
import WebKit

@MainActor final class Fixture:NSObject,WKNavigationDelegate,WKScriptMessageHandler {
    let web:WKWebView
    var loaded:CheckedContinuation<Void,Error>?
    var bridgeSeen=false
    override init(){let cfg=WKWebViewConfiguration();cfg.websiteDataStore = .nonPersistent();web=WKWebView(frame:NSRect(x:0,y:0,width:800,height:600),configuration:cfg);super.init();web.navigationDelegate=self;cfg.userContentController.add(self,name:"chengluAccountLogin")}
    func userContentController(_ userContentController:WKUserContentController,didReceive message:WKScriptMessage){bridgeSeen=message.frameInfo.isMainFrame && message.frameInfo.securityOrigin.protocol=="http" && message.frameInfo.securityOrigin.host=="127.0.0.1" && message.frameInfo.securityOrigin.port==4178 && (message.body as? [String:String])?["account_id"]=="A0123456789abcdef"}
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){loaded?.resume();loaded=nil}
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){loaded?.resume(throwing:error);loaded=nil}
    func load(_ html:String) async throws{try await withCheckedThrowingContinuation{loaded=$0;web.loadHTMLString(html,baseURL:URL(string:"http://127.0.0.1:4178"))}}
    func eval(code:String="",submit:Bool=false,ready:Bool=false) async throws->String {try await web.evaluateJavaScript(AccountLoginPolicy.script(email:"owned@example.test",code:code,submitEmail:submit,verifiedSession:ready)) as? String ?? ""}
    func check(_ value:Bool,_ name:String)throws{if !value{throw NSError(domain:"Fixture",code:1,userInfo:[NSLocalizedDescriptionKey:name])}}
    func run()async throws {
        try await load("<form onsubmit='event.preventDefault()'><input type=email><button type=submit>Continue</button></form>")
        try check(try await eval()=="email","email detection")
        try check(try await eval(submit:true)=="email_submitted","email submit")
        try check(try await web.evaluateJavaScript("document.querySelector('input').value") as? String=="owned@example.test","email fill")
        try await load("<form onsubmit='event.preventDefault()'><input autocomplete=one-time-code><button type=submit>Verify</button></form>")
        try check(try await eval(code:"123456")=="code_submitted","OTP submit")
        try check(try await eval(ready:true)=="login_required","expired session detection")
        try await load("<input placeholder='输入验证码'><button onclick='window.sent=true'>验证邮箱地址</button>")
        try check(try await eval(code:"123456")=="code_submitted","Chinese OTP outside form")
        try check(try await web.evaluateJavaScript("window.sent===true && document.querySelector('input').value==='123456'") as? Bool==true,"Chinese OTP button activated")
        try await load("<input type=email><button onclick='window.sent=true'>使用电子邮箱继续</button>")
        try check(try await eval(submit:true)=="email_submitted","Chinese email outside form")
        try await load("<input type=email><button>使用电子邮箱继续</button><button>使用电子邮箱继续</button>")
        try check(try await eval(submit:true)=="wait","ambiguous buttons do not submit")
        try await load("<p>若要继续，请点击发送至以下邮箱地址的链接 owned@example.test</p>")
        try check(try await eval()=="mail","Chinese magic link waiting")
        try await load("<div contenteditable=true role=textbox></div><div role=menu>other@example.test</div>")
        try check(try await eval()=="identity_other","wrong identity rejected")
        try await load("<div contenteditable=true role=textbox></div><div role=menu>owned@example.test</div>")
        try check(try await eval()=="ready","matching identity")
        try await load("<div contenteditable=true role=textbox></div><aside aria-label='侧边栏'><button aria-haspopup='menu' aria-label='Fixture Free' onclick=\"this.setAttribute('aria-expanded','true');document.getElementById('account').hidden=false\">Fixture Free</button></aside><div id=account aria-label='账户' hidden>owned@example.test</div>")
        try check(try await eval()=="identity_pending","actual desktop-style account button opened")
        try check(try await eval()=="ready","Chinese account container confirms exact identity")
        try await load("<div contenteditable=true role=textbox></div><button aria-haspopup='menu' aria-label='Fixture Free' onclick='window.unsafe=true'>Fixture Free</button>")
        try check(try await eval()=="identity_pending","unscoped plan-like button ignored")
        try check(try await web.evaluateJavaScript("window.unsafe!==true") as? Bool==true,"only sidebar account trigger may open")
        try await load("<h1>Unable to verify your browser</h1>")
        try check(try await eval()=="verification","challenge detection")
        try check(try await eval(ready:true)=="verification","challenge after login")
        try await load("<div contenteditable=true role=textbox></div><div role=menu>owned@example.test</div><p>您的账户无法使用 Claude 的回复。在您完成账户验证之前，无法继续。</p>")
        try check(try await eval()=="verification","account verification overrides matching identity")
        try check(try await eval(ready:true)=="verification","account verification after login")
        try await load("<div contenteditable=true role=textbox></div><div role=menu>owned@example.test</div><a href='https://portal.anthropic.com/verify'>Verify account</a>")
        try check(try await eval()=="verification","official account verification link")
        try await load("<div contenteditable=true role=textbox></div><div role=menu>owned@example.test</div><a hidden href='https://portal.anthropic.com/verify'>Hidden help</a>")
        try check(try await eval()=="ready","hidden link is not a verification prompt")
        _ = try await web.evaluateJavaScript("window.webkit.messageHandlers.chengluAccountLogin.postMessage({account_id:'A0123456789abcdef'});true")
        try await Task.sleep(nanoseconds:100_000_000);try check(bridgeSeen,"main frame origin and message")
        let result=try await web.callAsyncJavaScript("return {ticket:payload};",arguments:["payload":String(repeating:"a",count:43)],in:nil,contentWorld:.page)
        try check((result as? [String:String])?["ticket"]==String(repeating:"a",count:43),"async handoff object")
        let cookie=HTTPCookie(properties:[.domain:"claude.ai",.path:"/",.name:"sessionKey",.value:"SYNTHETIC-TEST-ONLY",.secure:"TRUE",HTTPCookiePropertyKey("HttpOnly"):"TRUE"])!
        await web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        let cookies=await web.configuration.websiteDataStore.httpCookieStore.allCookies()
        try check(cookies.contains{$0.name=="sessionKey" && $0.isSecure && $0.isHTTPOnly},"secure HttpOnly cookie")
        web.configuration.userContentController.removeScriptMessageHandler(forName:"chengluAccountLogin")
        print("Native WKWebView: 25 fixture checks passed; no external requests or real accounts")
    }
}
let app=NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do{try await Fixture().run();exit(0)}catch{print("Native WKWebView fixture failed: \(error as NSError)");exit(1)}
}
app.run()
