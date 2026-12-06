import Foundation

struct ClaudeDeviceAccount:Decodable,Identifiable {
    let id:String,label:String,email:String,tier:String,state:String
    let expiresAt:Double?
    let hasInvite:Bool
    let loginMode:String
    var available:Bool {state=="assigned" && ["magic_link","gmail_automatic"].contains(loginMode) && (expiresAt.map{$0>Date().timeIntervalSince1970*1000} ?? true)}
}
struct ClaudeAccountList:Decodable {let accounts:[ClaudeDeviceAccount]}

/// All external effects are injectable. No URL is retained in observable state or logs.
@MainActor final class ClaudeNativeLogin {
    struct Progress {let waiting:Bool;let remaining:Int;let message:String}
    typealias Request=(String,[String:Any])async throws->[String:Any]
    private let status:()async throws->GuardStatus
    private let request:Request
    private let open:(URL)->Bool
    private let copy:(String)->Void
    private let changed:(Progress)->Void
    private let sleep:(UInt64)async throws->Void
    private let uid:UInt32
    private var generation:UUID?
    private var requestID:String?
    private var protectionGeneration:String?
    private var deadline=Date.distantPast
    private var watcher:Task<Void,Never>?
    private var worker:Task<Void,Never>?
    init(uid:UInt32,status:@escaping()async throws->GuardStatus,request:@escaping Request,open:@escaping(URL)->Bool,copy:@escaping(String)->Void,changed:@escaping(Progress)->Void,sleep:@escaping(UInt64)async throws->Void={try await Task.sleep(nanoseconds:$0)}) {
        self.uid=uid;self.status=status;self.request=request;self.open=open;self.copy=copy;self.changed=changed;self.sleep=sleep
    }
    func start(accountID:String,kind:String) {
        guard generation==nil else{return}
        let run=UUID();generation=run;protectionGeneration=nil
        changed(Progress(waiting:true,remaining:120,message:"正在核验完整防护…"))
        worker=Task{await execute(run:run,accountID:accountID,kind:kind)}
    }
    func cancel(message:String="已取消等待，请重新发起登录。") {
        guard generation != nil else{return}
        generation=nil;watcher?.cancel();watcher=nil;worker?.cancel();worker=nil
        let id=requestID;requestID=nil
        changed(Progress(waiting:false,remaining:0,message:message))
        if let id{Task{_ = try? await request("/device/ai-accounts/login/cancel",["requestId":id])}}
    }
    private func gate(_ run:UUID)async throws {
        let latest=try await status()
        guard generation==run,!Task.isCancelled,ClaudeAccessPolicy.permits(latest,uid:uid),protectionGeneration==nil || protectionGeneration==latest.generation else{throw ChengluError.message("请恢复完整防护后重新登录。")};protectionGeneration=latest.generation
    }
    private func execute(run:UUID,accountID:String,kind:String)async {
        do {
            try await gate(run)
            let started=try await request("/device/ai-accounts/login/start",["accountId":accountID,"kind":kind])
            guard let id=started["requestId"] as? String,!id.isEmpty,id.count<=100 else{throw ChengluError.message("等待会话无效。")}
            guard generation==run,!Task.isCancelled else{_ = try? await request("/device/ai-accounts/login/cancel",["requestId":id]);return}
            requestID=id
            guard let email=started["email"] as? String,email.count<=254,!email.contains(where:{$0.isNewline}),let expiry=started["expiresAt"] as? Double,expiry.isFinite,expiry>Date().timeIntervalSince1970*1000,expiry<=Date().timeIntervalSince1970*1000+121000,started["loginURL"] as? String=="https://claude.ai/login" else{throw ChengluError.message("等待会话无效。")}
            deadline=Date(timeIntervalSince1970:expiry/1000)
            try await gate(run)
            copy(email)
            guard open(URL(string:"https://claude.ai/login")!) else{throw ChengluError.message("无法打开官方登录页。")}
            changed(Progress(waiting:true,remaining:max(0,Int(deadline.timeIntervalSinceNow)),message:"邮箱已复制，请在打开的页面粘贴并点击 Continue；正在等待官方邮件。"))
            watcher=Task{[weak self] in
                guard let self else{return}
                while self.generation==run && !Task.isCancelled {
                    do{try await self.sleep(1_000_000_000);try await self.gate(run)
                        guard self.deadline>Date() else{self.cancel(message:"120 秒等待已结束，请重新发起登录。");return}
                        self.changed(Progress(waiting:true,remaining:max(0,Int(self.deadline.timeIntervalSinceNow)),message:"邮箱已复制，请在官方页面点击 Continue；正在等待官方邮件。"))
                    }catch{if self.generation==run{self.cancel(message:"防护已暂停、出现冲突或状态无法确认，已取消等待；恢复完整防护后重试。")};return}
                }
            }
            while generation==run {
                try await sleep(2_000_000_000);try await gate(run)
                guard deadline>Date() else{cancel(message:"等待已超时，请重新发起登录。");return}
                let value=try await request("/device/ai-accounts/login/poll",["requestId":id])
                guard generation==run,!Task.isCancelled else{return}
                switch value["state"] as? String {
                case "waiting":continue
                case "ready":
                    guard let raw=value["url"] as? String,let url=URL(string:raw),ClaudeLaunchPolicy.allowsMagicLink(url) else{throw ChengluError.message("官方邮件链接未通过校验。")}
                    // Mandatory fresh status after delivery. No await or WebView between gate and open.
                    try await gate(run)
                    guard deadline>Date(),generation==run,open(url) else{throw ChengluError.message("未打开链接，请恢复完整防护后重试。")}
                    finish(run,message:"已打开官方邮件链接，请在浏览器确认登录或邀请结果。");return
                case "simulated":finish(run,message:"本机模拟收信已完成；未打开真实登录链接，也未登录 Claude。");return
                default:cancel(message:"等待会话已结束，请重新发起登录。");return
                }
            }
        }catch{if generation==run{cancel(message:"登录未完成，可能是防护、账号权益或邮件服务状态发生变化。链接未打开；请恢复完整防护后重试。")}}
    }
    private func finish(_ run:UUID,message:String) {
        guard generation==run else{return};generation=nil;requestID=nil;watcher?.cancel();watcher=nil;worker=nil
        changed(Progress(waiting:false,remaining:0,message:message))
    }
}
