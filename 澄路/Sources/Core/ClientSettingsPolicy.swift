import Foundation

enum ClientSettingsSection:String,CaseIterable {case general="常用设置",browser="浏览器保护",advanced="高级设置",about="关于与更新"}
enum ClientSettingsGroup:String,CaseIterable {
    case network="网络参数",preactivation="连接前阻断外网",time="时间与时区",process="Claude 进程",services="后台服务",recovery="排障与卸载"
}
struct ClientSettingsSelection:Equatable {
    var section:ClientSettingsSection = .general
    var group:ClientSettingsGroup?
    static func destination(_ value:SetupDestination)->Self {
        switch value {
        case .browser:return .init(section:.browser)
        case .time:return .init(section:.advanced,group:.time)
        case .backend:return .init(section:.advanced,group:.services)
        case .authorization:return .init(section:.about)
        default:return .init()
        }
    }
}

/// Text edits remain a draft until validated and explicitly saved. Switching
/// settings sections cannot accidentally change the live connection parameters.
struct NetworkSettingsDraft {
    var expectedIP="",exceptions="",mixedPort="",controllerPort=""
    init(preferences:Preferences=Preferences(),options:GuardOptions=GuardOptions()){
        expectedIP=options.expectedExitIPv4 ?? "";exceptions=options.exceptions.joined(separator:", ")
        mixedPort=String(preferences.mixedPort);controllerPort=String(preferences.controllerPort)
    }
    func validated()throws->(ip:String?,exceptions:[String],mixed:Int,controller:Int) {
        guard let mixed=Int(mixedPort),let controller=Int(controllerPort),(1024...65535).contains(mixed),(1024...65535).contains(controller),mixed != controller else{throw ChengluError.message("两个端口须为 1024–65535 之间的不同整数。")}
        let ip=expectedIP.trimmingCharacters(in:.whitespacesAndNewlines)
        guard ip.isEmpty || IPv4.isAddress(ip) else{throw ChengluError.message("请填写有效的 IPv4 地址，或留空使用自动检测。")}
        let ranges=exceptions.split(separator:",",omittingEmptySubsequences:false).map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}
        let values=exceptions.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? []:ranges
        guard values.count<=32,values.allSatisfy(IPv4.isPrivateCIDR) else{throw ChengluError.message("局域网例外只接受私有 IPv4 网段，使用逗号分隔，最多 32 条；例如 192.168.1.0/24。")}
        return (ip.isEmpty ? nil:ip,values,mixed,controller)
    }
}
