import Foundation

/// Separately installed root-owned grant; legacy preactivation grants do not
/// authorize these operations. Never accepts an arbitrary root command or UID.
enum RoutineControlPolicy {
    static let actions:Set<String>=["website-config","website-activate","proxy-clean","proxy-undo","screening-start","start","switch","pause","wifi-login","resume","stop","restore","block","preactivate","timezone","timezone-restore","time-sync","deep-check"]
    static func payload(_ envelope:[String:Any],uid:UInt32,console:UInt32,owner:UInt32,desired:String,trusted:Bool)throws->[String:Any] {
        guard trusted,uid>0,uid==console else{throw ChengluError.message("请先完成此版本的防护后台授权。")}
        guard desired=="idle" || owner==uid else{throw ChengluError.message("当前防护属于另一用户，未执行操作。")}
        guard Set(envelope.keys)==["action","payload"],envelope["action"] as? String=="client-control",var value=envelope["payload"] as? [String:Any],
              let action=value["action"] as? String,actions.contains(action),value["uid"]==nil else{throw ChengluError.message("不允许此客户端操作。")}
        value["uid"]=uid
        return value
    }
}

/// A rejected/uncertain mutation is never replayed with elevated privileges.
enum RoutineControlClient {
    static func run(_ payload:[String:Any],access:()async throws->Bool,send:([String:Any])async throws->[String:Any],legacy:()async throws->[String:Any])async throws->[String:Any] {
        if try await access(){return try await send(["action":"client-control","payload":payload])}
        return try await legacy()
    }
}

enum AuthorizationPurpose {
    static func text(_ command:String,action:String?=nil)->String {
        switch command {
        case "install-guard","prepare-guard-control":return "澄路需要安装或更新网络防护后台，并授权当前用户的连接、断开和安全检查。完成后，本版本日常操作无需重复输入管理员密码。"
        case "uninstall-guard":return "澄路需要移除系统防护后台并恢复其网络设置；账号和配置保留。"
        case "rescue-guard":return "澄路需要修复无法正常恢复的网络设置，此次为应急恢复。"
        case "quit-guard":return "澄路需要恢复网络并停止旧版防护后台。"
        default:
            let names=["start":"连接线路","switch":"切换线路","stop":"断开线路","restore":"恢复网络","deep-check":"运行深度检查","timezone":"同步出口时区","time-sync":"校准系统时间","pause":"暂停连接","resume":"恢复连接"]
            return "澄路需要"+(names[action ?? ""] ?? "调整网络防护")+"。当前后台尚未授权此版本；完成后台更新后可复用日常操作授权。"
        }
    }
}
