import Foundation
import Combine
import Darwin

/// The account-card entry point always uses the native, default-browser flow.
/// Environment-specific transport is injected; it cannot substitute a WebView
/// or a session-key delivery path for the device login protocol.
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
    }
    @Published var accounts=[ClaudeDeviceAccount]()
    @Published var loading=false
    @Published var issue=""
    @Published var openingWeb=false
    @Published var webMessage=""
    @Published var progress=ClaudeNativeLogin.Progress(waiting:false,remaining:0,message:"")
    private let dependencies:Dependencies
    private var webGeneration=UUID()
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
    func launch(_ accountID:String,kind:String="login") {
        guard !loading,!progress.waiting else{return}
        guard ["login","invite"].contains(kind),let account=accounts.first(where:{$0.id==accountID}),
              account.available,kind != "invite" || account.hasInvite else{
            issue="此账号尚未分配、已失效或没有可接受的团队邀请。请刷新账号状态。";return
        }
        issue=""
        // ClaudeNativeLogin rechecks live protection before start, while waiting
        // and immediately after delivery. Only its native opener receives links.
        login.start(accountID:accountID,kind:kind)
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
