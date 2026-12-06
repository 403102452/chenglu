import AppKit
import SwiftUI
import ApplicationServices

private final class DesktopLoginRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
}
@MainActor private final class DesktopLoginMailService {
    private var token="",origin:URL?,expiry=Date.distantPast,complete=false
    private let session:URLSession
    init(){let c=URLSessionConfiguration.ephemeral;c.httpCookieStorage=nil;c.httpShouldSetCookies=false;c.urlCache=nil;c.timeoutIntervalForRequest=25;c.timeoutIntervalForResource=30;session=URLSession(configuration:c,delegate:DesktopLoginRedirect(),delegateQueue:nil)}
    static func device(_ path:String,_ body:[String:Any]?=nil)async throws->Data {
        let value=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
        guard let id=UUID(uuidString:value) else{throw ChengluError.message("请先激活绑定本机。")}
        return try await BusinessRuntime.shared.request(path,token:KeychainStore.get(id,allowInteraction:false),body:body)
    }
    func begin(accountID:String,email:String)async throws {
        let data=try await Self.device("/device/ai-accounts/launch",["accountId":accountID]);try Task.checkCancellation()
        guard let result=try JSONSerialization.jsonObject(with:data) as? [String:Any],let grant=AccountLoginTicket(payload:result,accountID:accountID) else{throw ChengluError.message("登录授权无效，请重试。")}
        if BusinessRuntime.shared.websiteManaged{origin=URL(string:try WebsiteAuthority.read(BusinessRuntime.shared.folder).origin)}else{origin=BusinessRuntime.origin}
        let claim=try await request("claim",["ticket":grant.ticket]);try Task.checkCancellation()
        guard claim["email"] as? String==email,claim["product_id"] as? String=="claude",claim["email_login"] as? Bool==true,
              let access=claim["access_token"] as? String,AccountLoginPolicy.capability(access),let expires=claim["expires_at"] as? Double,
              let deadline=AccountLoginPolicy.deadline(expiry:expires) else{throw ChengluError.message("登录邮件授权与所选账号不一致，请刷新账号后重试。")}
        token=access;expiry=deadline
    }
    private func request(_ action:String,_ body:[String:Any]=[:])async throws->[String:Any] {
        guard let origin else{throw ChengluError.message("账号服务地址不可用。")}
        var r=URLRequest(url:origin.appendingPathComponent("api/client/account-login/"+action));r.httpMethod="POST"
        r.setValue("application/json",forHTTPHeaderField:"Content-Type");if !token.isEmpty{r.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")}
        r.httpBody=try JSONSerialization.data(withJSONObject:body)
        let (data,response)=try await session.data(for:r);try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode==200,data.count<65536,let object=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw ChengluError.message("后台收信服务暂时不可用。请点击重新尝试；持续失败请联系服务方检查收信配置，无需在本机登录邮箱。")}
        return object
    }
    func mail(_ email:String)async throws->AccountLoginMail? {guard Date()<expiry else{throw ChengluError.message("本次收信授权已过期，请重试。")};return AccountLoginMail(payload:try await request("mail"),email:email,leaseExpiry:expiry)}
    func report(_ email:String)async throws{_ = try await request("report",["state":"ready","verified_email":email]);complete=true}
    func cancel()async{if !token.isEmpty,!complete{_ = try? await request("report",["state":"cancelled"])};token="";session.invalidateAndCancel()}
}

@MainActor final class ClaudeDesktopLoginPresentation:ObservableObject {
    @Published var progress=ClaudeDesktopLogin.Progress(percent:0,title:"准备登录 Claude",detail:"正在核验账号与防护状态。")
}
struct ClaudeDesktopLoginView:View {
    @ObservedObject var model:ClaudeDesktopLoginPresentation
    var permission:()->Void;var checkPermission:()->Void;var restart:()->Void;var open:()->Void;var retry:()->Void;var close:()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            HStack{Image(systemName:model.progress.finished ? "checkmark.circle.fill":"person.crop.circle.badge.checkmark").foregroundStyle(.teal);Text(model.progress.title).font(.title3.bold());Spacer()}
            if model.progress.needsPermission {
                Label("等待系统授权 · 登录尚未开始",systemImage:"lock.shield").font(.callout).foregroundStyle(.secondary)
            }else{
                HStack{ProgressView(value:Double(model.progress.percent),total:100).tint(.teal);Text("\(model.progress.percent)%").font(.system(.body,design:.monospaced)).frame(width:48,alignment:.trailing)}
                Text("按已完成的步骤显示进度").font(.caption).foregroundStyle(.secondary)
            }
            Text(model.progress.detail).font(.body).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
            Spacer(minLength:0)
            if model.progress.needsPermission {
                HStack{Button("打开辅助功能设置",action:permission).buttonStyle(.borderedProminent);Button("已开启，继续",action:checkPermission)}
                Button("重启澄路并继续",action:restart)
                    .help("只重启澄路界面，保持防护后台和当前线路；启动后重新核验账号与权限。")
            }else if !model.progress.finished && !model.progress.failed{Text("剩余 \(model.progress.remaining) 秒；超时会停止并保留原因。").font(.caption).foregroundStyle(.secondary)}
            HStack{
                if model.progress.failed{Button("重新尝试",action:retry).buttonStyle(.borderedProminent)}
                if !model.progress.finished{Button("查看 Claude",action:open)}
                Spacer();Button(model.progress.finished ? "完成":"取消",action:close)
            }.controlSize(.regular)
        }.padding(24).frame(width:480,height:350).background(Color(nsColor:.windowBackgroundColor))
    }
}
@MainActor final class ClaudeDesktopLoginWindow:NSWindowController,NSWindowDelegate {
    private static var active=[String:ClaudeDesktopLoginWindow]()
    private let accountID:String
    let presentation=ClaudeDesktopLoginPresentation()
    private var flow:ClaudeDesktopLogin?,closed=false,succeeded=false
    private var finishing:Task<Void,Never>?
    private var makeDependencies:()->ClaudeDesktopLogin.Dependencies
    init(accountID:String,dependencies:@escaping()->ClaudeDesktopLogin.Dependencies){
        self.accountID=accountID;makeDependencies=dependencies
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:528,height:398),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="澄路 · 登录 Claude";window.isReleasedWhenClosed=false;window.level = .floating
        super.init(window:window);window.delegate=self
        window.contentView=NSHostingView(rootView:ClaudeDesktopLoginView(model:presentation,permission:{
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)
            NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        },checkPermission:{[weak self] in self?.checkPermission()},restart:{[weak self] in self?.restart()},open:{[weak self] in self?.openClaude()},retry:{[weak self] in self?.start()},close:{[weak self] in self?.close()})
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){[weak self] _ in
                if self?.presentation.progress.needsPermission==true{self?.checkPermission(showGuidance:false)}
            })
        window.center()
    }
    required init?(coder:NSCoder){fatalError("init(coder:) is not supported")}
    func start(){
        guard !closed else{return};flow?.cancel();finishing?.cancel()
        let instance=UUID();attempt=instance
        flow=ClaudeDesktopLogin(makeDependencies()){[weak self] state in
            guard let self,!self.closed,self.attempt==instance else{return};self.presentation.progress=state
            if state.finished {
                self.succeeded=true
                self.finishing=Task { [weak self] in try? await Task.sleep(nanoseconds:800_000_000);guard !Task.isCancelled else{return};self?.close() }
            }
        }
        showWindow(nil);flow?.start()
    }
    private var attempt=UUID()
    private func checkPermission(showGuidance:Bool=true){
        guard presentation.progress.needsPermission else{return}
        if AXIsProcessTrusted(){start()}
        else if showGuidance{presentation.progress.detail="当前版本仍未取得授权。请在系统设置 → 隐私与安全 → 辅助功能（或“设备控制和数据访问”）开启澄路；已开启时，点击“重启澄路并继续”。若更新后旧授权失效，请移除列表里的澄路，再添加当前应用。"}
    }
    private func restart(){do{try DesktopLoginRestart.restart(accountID:accountID)}catch{presentation.progress.detail=error.localizedDescription}}
    private func openClaude(){Task{do{_ = try await ClaudeDesktopLauncher.open()}catch{presentation.progress.detail="无法唤起 Claude，请确认已安装官方客户端。"}}}
    func windowWillClose(_ notification:Notification){closed=true;attempt=UUID();finishing?.cancel();flow?.cancel();Self.active.removeValue(forKey:accountID)}
    static func open(accountID:String)async throws {
        if let existing=active[accountID]{existing.showWindow(nil);throw ChengluError.message("该账号已有登录窗口，请在窗口中继续。")}
        let controller=ClaudeDesktopLoginWindow(accountID:accountID,dependencies:{live(accountID:accountID)})
        active[accountID]=controller;controller.start()
        do{while !controller.closed{try await Task.sleep(nanoseconds:100_000_000)}}catch{controller.close();throw error}
        guard controller.succeeded else{throw ChengluError.message("已取消本次登录。")}
    }
    private static func live(accountID:String)->ClaudeDesktopLogin.Dependencies {
        let bridge=ClaudeDesktopAccess(),mail=DesktopLoginMailService()
        return .init(account:{
            let data=try await DesktopLoginMailService.device("/device/ai-accounts")
            guard let account=try JSONDecoder().decode(ClaudeAccountList.self,from:data).accounts.first(where:{$0.id==accountID && $0.available}) else{throw ChengluError.message("此账号已失效或未分配给本机，请刷新我的账号。")};return account
        },status:{try await ProtectionBridge.status()},launch:{
            guard try await ClaudeDesktopLauncher.open(),let app=NSRunningApplication.runningApplications(withBundleIdentifier:ClaudeDesktopLauncher.bundleID).first else{throw ChengluError.message("未找到 Claude 官方客户端。请安装后重试，或选择单独的网页邮件登录。")}
            await bridge.attach(app.processIdentifier)
        },trusted:{AXIsProcessTrusted()},observe:{try await bridge.observe()},perform:{try await bridge.perform($0)},beginMail:{try await mail.begin(accountID:accountID,email:$0)},mail:{try await mail.mail($0)},report:{try await mail.report($0)},cancel:{await mail.cancel()},openMailLink:{url in
            guard AccountLoginPolicy.mailLink(url) else{return false}
            return NSWorkspace.shared.open(url)
        })
    }
}
