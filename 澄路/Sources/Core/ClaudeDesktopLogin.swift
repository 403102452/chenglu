import Foundation

/// Desktop authentication is confirmed only by the official app's account
/// identity AND its chat composer. Mail delivery and app launch are not success.
@MainActor final class ClaudeDesktopLogin {
    enum Observation:Equatable {case waiting,signIn,email,code,mail,accountMenu,authenticated(String),manual(String)}
    enum Action:Equatable {case signIn,openAccountMenu,email(String),code(String),closeAccountMenu}
    struct Progress {
        var percent:Int;var title:String;var detail:String
        var remaining:Int=270;var needsPermission=false;var finished=false;var failed=false
    }
    struct Dependencies {
        var account:()async throws->ClaudeDeviceAccount
        var status:()async throws->GuardStatus
        var launch:()async throws->Void
        var trusted:()->Bool
        var observe:()async throws->Observation
        var perform:(Action)async throws->Bool
        var beginMail:(String)async throws->Void
        var mail:(String)async throws->AccountLoginMail?
        var report:(String)async throws->Void
        var cancel:()async->Void
        var sleep:(UInt64)async throws->Void={try await Task.sleep(nanoseconds:$0)}
        var openMailLink:(URL)async throws->Bool={_ in false}
    }
    private let d:Dependencies
    private let changed:(Progress)->Void
    private var worker:Task<Void,Never>?,watchdog:Task<Void,Never>?
    private var run:UUID?,generation:String?,deadline=Date.distantPast
    private(set) var progress=Progress(percent:0,title:"准备登录 Claude",detail:"正在核验账号与防护状态。")
    init(_ dependencies:Dependencies,changed:@escaping(Progress)->Void){d=dependencies;self.changed=changed}
    private func publish(_ percent:Int,_ title:String,_ detail:String,permission:Bool=false){
        progress.percent=max(progress.percent,percent);progress.title=title;progress.detail=detail
        progress.needsPermission=permission;progress.remaining=max(0,Int(deadline.timeIntervalSinceNow));changed(progress)
    }
    private func active(_ id:UUID)throws {guard run==id,!Task.isCancelled,Date()<deadline else{throw CancellationError()}}
    private func protect(_ id:UUID)async throws {
        try active(id);let s=try await d.status();try active(id)
        guard ClaudeAccessPolicy.permits(s,uid:getuid()),generation==nil || generation==s.generation else{throw ChengluError.message("网络防护发生变化。请恢复完整防护后重试。")};generation=s.generation
    }
    func start(limit:TimeInterval=270){
        guard run==nil else{return};let id=UUID();run=id;generation=nil
        deadline=Date().addingTimeInterval(min(270,max(0.05,limit)))
        progress = .init(percent:0,title:"准备登录 Claude",detail:"正在核验账号与防护状态。")
        publish(5,"核验账号与防护","正在确认当前账号仍分配给本机。")
        watchdog=Task { [weak self] in
            while !Task.isCancelled {
                do{try await Task.sleep(nanoseconds:250_000_000)}catch{return}
                guard let self,self.run==id else{return}
                if Date()>=self.deadline {self.fail(self.timeoutMessage,id:id);return}
                self.progress.remaining=max(0,Int(self.deadline.timeIntervalSinceNow));self.changed(self.progress)
            }
        }
        worker=Task { [weak self] in
            guard let self else{return}
            do{try await self.execute(id)}catch{
                guard self.run==id else{return}
                self.fail(Date()>=self.deadline ? self.timeoutMessage:((error as? ChengluError)?.errorDescription ?? "登录未完成。请打开 Claude 查看官方提示，处理后重试。"),id:id)
            }
        }
    }
    private func awaitPermission(_ id:UUID) {
        guard run==id else{return}
        run=nil;watchdog?.cancel();watchdog=nil;worker=nil
        progress.needsPermission=true;progress.remaining=0
        progress.title="先完成一次系统授权"
        progress.detail="在系统设置中开启澄路的辅助功能，返回后将重新检查。若开关已开启仍未生效，点击“重启澄路并继续”；原线路会保持运行。"
        changed(progress)
    }
    private func execute(_ id:UUID)async throws {
        try await protect(id);let account=try await d.account();try active(id)
        guard account.available,account.email.contains("@"),!account.email.contains("*") else{throw ChengluError.message("账号资料不可用，请刷新我的账号。")}
        try await protect(id);publish(15,"正在唤起 Claude","正在打开本机官方客户端，保留已有登录状态。")
        try await d.launch();try active(id)
        var requested=false,mailStarted=false,lastCode="",lastMail=Date.distantPast,lastSignIn=Date.distantPast,openedLink=false
        let launched=Date()
        while true {
            try await protect(id)
            if !d.trusted(){
                if mailStarted{throw ChengluError.message("辅助功能授权已变化，已停止填写验证码。请重新授权并再次登录。")}
                awaitPermission(id);return
            }
            let state=try await d.observe();try active(id)
            switch state {
            case .authenticated(let email):
                guard email.lowercased()==account.email.lowercased() else{throw ChengluError.message("Claude 当前登录的是其他账号。请在 Claude 中自行确认是否切换，再重试；本次未退出或替换已有账号。")}
                publish(90,"正在确认桌面端登录","已识别当前账号，正在复核授权与防护状态。")
                try await confirmDesktop(account.email,id:id)
                let current=try await d.account();try active(id)
                guard current.id==account.id,current.available,current.email.lowercased()==email.lowercased() else{throw ChengluError.message("账号分配已变化，请刷新后重试。")}
                try await protect(id)
                if mailStarted{try await d.report(account.email);try active(id)}
                try active(id);_ = try await d.perform(.closeAccountMenu);try active(id)
                progress.finished=true;publish(100,"Claude 登录完成","已确认桌面端登录的是所选账号，即将关闭此弹窗。")
                run=nil;watchdog?.cancel();return
            case .accountMenu:
                publish(85,"正在核对桌面端账号","正在读取 Claude 账户菜单中的邮箱，确认与所选账号一致。")
                try await protect(id);_ = try await d.perform(.openAccountMenu);try active(id)
            case .signIn:
                publish(25,"准备官方登录","正在打开 Claude 的官方登录入口。")
                if Date().timeIntervalSince(lastSignIn)>=3 {
                    try await protect(id);_ = try await d.perform(.signIn);try active(id);lastSignIn=Date()
                }
            case .email:
                if !requested {
                    if account.loginMode=="gmail_automatic",!mailStarted {
                        publish(30,"准备邮件验证","正在建立本次登录的收信授权。")
                        try await d.beginMail(account.email);try active(id);mailStarted=true
                    }
                    publish(35,"请求登录邮件","正在官方客户端填写所选账号邮箱。")
                    try await protect(id);requested=try await d.perform(.email(account.email));try active(id)
                    if !requested{publish(35,"请在 Claude 中继续","已定位邮箱输入框，但无法确认提交按钮。请在官方客户端点击继续；系统会继续核验结果。")}
                }else{publish(40,"等待官方页面响应","邮箱已提交。若 Claude 提示重发或其他验证，请在官方客户端处理。")}
            case .code,.mail:
                if openedLink {
                    publish(75,"已打开官方验证链接","请完成官方页面提示；正在等待 Claude 桌面端确认所选账号。")
                    try await d.sleep(1_000_000_000);continue
                }
                if lastCode.isEmpty{publish(45,"后台正在接收登录邮件","无需打开邮箱。后台收到验证码后自动填写；收到官方登录链接后自动打开验证。")}
                if !mailStarted || !requested {
                    throw ChengluError.message("Claude 停留在上一次邮件验证页，无法关联到本次登录。请在 Claude 返回邮箱输入页，再点击重新尝试；后台会自动接收新邮件，无需打开邮箱。")
                }else if Date().timeIntervalSince(lastMail)>=6 {
                    lastMail=Date();let mail=try await d.mail(account.email);try active(id)
                    if let mail,mail.isValid(),let code=mail.code,code != lastCode {
                        publish(60,"已收到验证码","正在将验证码填入本次官方客户端登录。")
                        try await protect(id)
                        if mail.isValid(),try await d.perform(.code(code)){try active(id);lastCode=code;publish(75,"已提交验证码","正在等待 Claude 确认登录，随后核对客户端账号。")}
                        else{publish(60,"验证码尚未提交","官方输入界面尚未就绪，将自动重试；也可在 Claude 中完成验证。")}
                    }else if let mail,let link=mail.link {
                        let current=try await d.account();try active(id)
                        guard current.id==account.id,current.available,current.email.lowercased()==account.email.lowercased(),AccountLoginPolicy.mailLink(link) else{throw ChengluError.message("邮件登录授权已变化，请重新发起登录。")}
                        try await protect(id)
                        guard mail.isValid() else{throw ChengluError.message("登录邮件已过期，请重新发起登录。")}
                        publish(60,"已收到官方登录邮件","正在打开本次官方验证链接，随后核对 Claude 桌面端账号。")
                        guard try await d.openMailLink(link) else{throw ChengluError.message("后台已收到登录邮件，但系统未能打开官方验证链接。请确认默认浏览器可用后点击重新尝试，无需打开邮箱。")}
                        try active(id);openedLink=true
                        publish(75,"已打开官方验证链接","正在等待 Claude 桌面端确认账号；如官方页面有额外提示，请按提示完成。")
                    }else if !lastCode.isEmpty{publish(75,"等待验证结果","验证码已提交。请查看 Claude 是否提示验证码失效或需要进一步验证。")}
                }
            case .manual(let message):publish(max(progress.percent,25),"需要你在 Claude 中继续",message)
            case .waiting:
                if Date().timeIntervalSince(launched)>15{publish(max(progress.percent,25),"等待 Claude 登录结果","请查看 Claude 或它打开的官方浏览器登录页，完成页面提示。系统将继续核验桌面端；不会自动处理人机验证或同意条款。")}
            }
            try await d.sleep(1_000_000_000)
        }
    }
    private func confirmDesktop(_ email:String,id:UUID)async throws {
        // Read identity again without reopening the application and dismissing
        // its menu. Transient accessibility rebuilds still get bounded retries.
        for _ in 0..<8 {
            try await protect(id)
            guard d.trusted() else{throw ChengluError.message("辅助功能授权已变化，请重新授权后核验登录。")}
            let state=try await d.observe();try active(id)
            switch state {
            case .authenticated(let current):
                guard current.lowercased()==email.lowercased() else{throw ChengluError.message("桌面端当前账号与所选账号不一致，请重试核验。")}
                return
            case .accountMenu:
                _ = try await d.perform(.openAccountMenu);try active(id)
            case .waiting:break
            default:throw ChengluError.message("桌面端登录状态发生变化，请重试核验。")
            }
            try await d.sleep(250_000_000)
        }
        throw ChengluError.message("Claude 已打开，但暂时无法读到账号信息。请点击重新尝试核验，无需重新打开邮件。")
    }
    private var timeoutMessage:String {"本次登录已超时，已停止自动操作。停在“\(progress.title)”。请查看 Claude 官方提示，处理后点击重新尝试。"}
    private func fail(_ message:String,id:UUID){
        guard run==id else{return};run=nil;worker?.cancel();watchdog?.cancel()
        progress.failed=true;progress.needsPermission=false;progress.title="登录尚未完成";progress.detail=message;changed(progress)
        Task{await d.cancel()}
    }
    func cancel(){run=nil;worker?.cancel();watchdog?.cancel();Task{await d.cancel()}}
}
