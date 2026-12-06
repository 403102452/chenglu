import Foundation
import Combine
import Darwin

/// Bound-account entry point. Legacy links open the default browser; accounts
/// configured for Gmail use the isolated native automatic verification window.
/// Both paths obtain device-scoped authorization and require live protection.
@MainActor final class WebsiteAccountsModel:ObservableObject {
    struct Dependencies {
        let start:()async->Void
        let request:(String,[String:Any]?)async throws->[String:Any]
        let status:()async throws->GuardStatus
        let open:(URL)->Bool
        let copy:(String)->Void
        let webURLAllowed:(URL)throws->Bool
        var sleep:(UInt64)async throws->Void={try await Task.sleep(nanoseconds:$0)}
        var manualURL:()throws->URL?={nil}
        var automaticLogin:((String)async throws->Void)?=nil
        var desktopOpen:((String)async throws->Bool)?=nil
        var desktopLogin:((String)async throws->Void)?=nil
    }
    @Published var accounts=[ClaudeDeviceAccount]()
    @Published var loading=false
    @Published var issue=""
    @Published var openingWeb=false
    @Published var webMessage=""
    @Published var progress=ClaudeNativeLogin.Progress(waiting:false,remaining:0,message:"")
    private let dependencies:Dependencies
    private var webGeneration=UUID()
    private var launchTask:Task<Void,Never>?
    private var launchGeneration=UUID()
    lazy var login=ClaudeNativeLogin(uid:getuid(),status:dependencies.status,request:{[weak self] path,body in
        guard let self else{throw CancellationError()}
        return try await self.dependencies.request(path,body)
    },open:dependencies.open,copy:dependencies.copy,changed:{[weak self] in self?.progress=$0},sleep:dependencies.sleep)

    init(dependencies:Dependencies){self.dependencies=dependencies}
    func load()async {
        guard !loading else{return};loading=true;issue="";defer{loading=false}
        await dependencies.start()
        do {
            let value=try await dependencies.request("/device/ai-accounts",nil)
            accounts=try JSONDecoder().decode(ClaudeAccountList.self,from:JSONSerialization.data(withJSONObject:value)).accounts
        }catch {
            accounts=[]
            if case ChengluError.message(let reason)=error{issue=reason}
            else{issue="无法读取本机账号。请确认设备已激活、授权有效且官网服务可用。"}
        }
    }
    func launch(_ accountID:String,kind:String="login",preferDesktop:Bool=true) {
        guard !loading,!progress.waiting else{return}
        guard ["login","invite"].contains(kind),let account=accounts.first(where:{$0.id==accountID}),
              account.available,kind != "invite" || account.hasInvite else{
            issue="此账号尚未分配、已失效或没有可接受的团队邀请。请刷新账号状态。";return
        }
        issue=""
        if preferDesktop,kind=="login",let desktopLogin=dependencies.desktopLogin {
            loading=true;let generation=UUID();launchGeneration=generation
            progress = .init(waiting:false,remaining:0,message:"请查看登录小弹窗中的进度。")
            launchTask=Task {
                defer{if launchGeneration==generation{loading=false;launchTask=nil}}
                do{try await desktopLogin(accountID);guard !Task.isCancelled,launchGeneration==generation else{return}
                    progress = .init(waiting:false,remaining:0,message:"已确认所选账号登录 Claude 桌面端。")
                }catch{guard !Task.isCancelled,launchGeneration==generation else{return}
                    progress = .init(waiting:false,remaining:0,message:"")
                    issue=(error as? ChengluError)?.errorDescription ?? "桌面端登录未完成，请重试。"
                }
            }
            return
        }
        if preferDesktop,kind=="login",let desktop=dependencies.desktopOpen {
            loading=true;let generation=UUID();launchGeneration=generation
            progress = .init(waiting:false,remaining:0,message:"正在核验账号并打开 Claude 桌面端…")
            launchTask=Task {
                defer{if launchGeneration==generation{loading=false;launchTask=nil}}
                do {
                    let opened=try await desktop(accountID)
                    guard !Task.isCancelled,launchGeneration==generation else{return}
                    if opened {
                        progress = .init(waiting:false,remaining:0,message:"已打开 Claude 桌面端，并保留原有登录状态。请核对当前邮箱；若桌面端要求登录，请在桌面端完成官方流程。“网页邮件登录”仅登录独立网页窗口。")
                    }else{
                        progress = .init(waiting:false,remaining:0,message:"未检测到 Claude 桌面端，正在打开网页登录…")
                        if account.loginMode=="gmail_automatic" {
                            guard let automatic=dependencies.automaticLogin else{throw ChengluError.message("自动登录组件尚未就绪，请更新客户端。")}
                            try await automatic(accountID)
                            guard !Task.isCancelled,launchGeneration==generation else{return}
                            progress = .init(waiting:false,remaining:0,message:"已打开网页邮件登录窗口，请查看该窗口中的进度和官方提示。")
                        }else{login.start(accountID:accountID,kind:kind)}
                    }
                }catch{
                    guard !Task.isCancelled,launchGeneration==generation else{return}
                    progress = .init(waiting:false,remaining:0,message:"")
                    issue=(error as? ChengluError)?.errorDescription ?? "未能打开 Claude，请检查安装及网络防护后重试。"
                }
            }
            return
        }
        // ClaudeNativeLogin rechecks live protection before start, while waiting
        // and immediately after delivery. Only its native opener receives links.
        if accounts.first(where:{$0.id==accountID})?.loginMode=="gmail_automatic" {
            guard kind=="login",let automatic=dependencies.automaticLogin else{issue="自动登录组件尚未就绪，请更新客户端。";return}
            loading=true;let generation=UUID();launchGeneration=generation
            progress = .init(waiting:false,remaining:0,message:"正在准备网页邮件登录…")
            launchTask=Task {
                defer{if launchGeneration==generation{loading=false;launchTask=nil}}
                do{try await automatic(accountID);guard !Task.isCancelled,launchGeneration==generation else{return}
                    progress = .init(waiting:false,remaining:0,message:"已打开网页邮件登录窗口；此窗口与桌面端分别登录，不会替换桌面端原有账号。")
                }catch{if !Task.isCancelled,launchGeneration==generation{issue="自动登录未启动，请检查完整防护、账号分配和后台邮件配置。"}}
            }
            return
        }
        login.start(accountID:accountID,kind:kind)
    }
    func cancelLaunch() {
        guard launchTask != nil else{return}
        launchGeneration=UUID();launchTask?.cancel();launchTask=nil;loading=false
        progress = .init(waiting:false,remaining:0,message:"已取消打开 Claude。")
    }
    func web(_ target:String)async {
        guard !openingWeb else{return}
        let generation=UUID();webGeneration=generation;openingWeb=true;issue="";webMessage="正在打开客户中心…"
        defer{if webGeneration==generation{openingWeb=false;if Task.isCancelled{webMessage=""}}}
        do {
            guard ["renew","tickets","orders"].contains(target) else{throw ChengluError.message("客户中心入口无效。")}
            let value=try await dependencies.request("/device/web-login",["target":target])
            guard webGeneration==generation,!Task.isCancelled else{return}
            guard let raw=value["url"] as? String,let expiry=value["expiresAt"] as? Double,
                  let url=CustomerCenterURLPolicy.ticket(raw,expiresAt:expiry),try dependencies.webURLAllowed(url)
            else{throw ChengluError.message("免登地址无效。")}
            guard dependencies.open(url) else{throw ChengluError.message("无法打开客户中心。")}
            webMessage="已在默认浏览器打开客户中心。"
        }catch{
            guard webGeneration==generation,!Task.isCancelled else{return}
            webMessage=""
            if error is CancellationError{return}
            if case ChengluError.message(let reason)=error {
                if reason.contains("退款"){issue="关联权益正在退款，暂不能使用免登。请直接登录官网处理售后。"}
                else if reason.contains("到期") || reason.contains("停用") {issue="设备授权已到期或停用，无法使用免登。请直接登录官网处理续费或售后。"}
                else if reason.contains("撤销") || reason.contains("凭据已失效") || reason.contains("绑定") || reason.contains("激活") {issue="本机绑定已失效或尚未完成。请重新激活，或直接登录官网处理订单。"}
                else{issue="客户中心免登未完成。请稍后重试，或直接登录官网。"}
            }else{issue="客户中心免登未完成。请稍后重试，或直接登录官网。"}
        }
    }
    func cancelWeb() {
        webGeneration=UUID();openingWeb=false;webMessage=""
    }
    func openCustomerCenterManually() {
        cancelWeb();issue=""
        do {
            guard let url=try dependencies.manualURL(),CustomerCenterURLPolicy.manual(url),dependencies.open(url)
            else{throw ChengluError.message("客户中心地址不可用。")}
            webMessage="已打开客户中心；如未登录，请使用官网账号登录。"
        }catch{issue="无法打开已配置的客户中心，请检查官网接入配置。"}
    }
}
