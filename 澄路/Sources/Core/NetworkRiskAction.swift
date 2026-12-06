import Foundation

enum NetworkRiskAction:Identifiable,Equatable {
    case pause(Int),wifiLogin,disconnect,quit,recover
    var id:String {String(describing:self)}
    var title:String {switch self{case .pause(let n):return "暂停连接 \(n) 分钟";case .wifiLogin:return "认证 Wi-Fi";case .disconnect:return "断开防护";case .quit:return "断开并退出澄路";case .recover:return "恢复网络"}}
    static func defaultsToExit(_ kind:String)->Bool {kind=="Claude 桌面端" || kind=="Claude Cowork"}
}

enum ApplicationExitPolicy {
    static func preserveTray(protected:Bool,quitAuthorized:Bool,updateAuthorized:Bool)->Bool {protected && !quitAuthorized && !updateAuthorized}
}
