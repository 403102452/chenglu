import Foundation

enum ManagedScreening {
    static func filter(_ provider:Data,binding:BusinessBinding,expectedIPv4:String?)throws->Data {
        guard let approved=binding.approvedNodeDigests,!approved.isEmpty,approved.count<=256,
              let ip=binding.screenedIPv4,NodeScreeningPolicy.publicIPv4(ip),ip==expectedIPv4 else{throw ChengluError.message("后台出口缺少当前筛选结果或IP不一致，请重新检测。")}
        let nodes=try NodePolicy.sanitize(provider).filter{try approved.contains(NodeScreeningPolicy.identity($0))}
        guard !nodes.isEmpty else{throw ChengluError.message("后台线路已更新，旧筛选结果失效；请停止连接后重新检测。")}
        return try JSONSerialization.data(withJSONObject:["proxies":nodes],options:[.sortedKeys,.withoutEscapingSlashes])
    }
}
