import Foundation

/// One authorization during setup, then one narrowly authenticated control RPC.
/// Never replay a mutation automatically after a timeout or an unknown result.
@MainActor enum PreactivationClient {
    static func set(_ enabled:Bool,request:([String:Any])async throws->[String:Any],install:()async throws->Void,legacyStop:()async throws->GuardStatus,progress:(String)->Void)async throws->GuardStatus {
        progress("正在核验后台授权…")
        var access=try? await request(["action":"preactivation-access"])
        if access?["trusted"] as? Bool != true {
            if !enabled {
                progress("旧后台需要最后一次管理员授权以恢复网络…")
                return try await legacyStop()
            }
            progress("首次安装或版本更新需要一次管理员授权…")
            try await install()
            access=try await request(["action":"preactivation-access"])
            guard access?["trusted"] as? Bool==true else{throw ChengluError.message("后台尚未完成此版本的开关授权，请重试安装；网络状态未改变。")}
        }
        progress(enabled ? "正在开启公网阻断…" : "正在关闭阻断并恢复网络…")
        let result=try await request(["action":"preactivation-set","enabled":enabled])
        let status=try JSONDecoder().decode(GuardStatus.self,from:JSONSerialization.data(withJSONObject:result))
        guard enabled ? status.mode=="preactivation" && status.phase=="preactivation" && status.firewallLoaded && status.ipv6Blocked : status.phase=="idle" && !status.firewallLoaded else{throw ChengluError.message("后台尚未确认开关已生效，请查看当前状态；未重复执行操作。")}
        return status
    }
}
