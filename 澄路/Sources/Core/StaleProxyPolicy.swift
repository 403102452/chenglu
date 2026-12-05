import Foundation

enum StaleProxyPolicy {
    static let undoSeconds:TimeInterval=120
    static func disabled(_ current:[String:Any],activeConflicts:[String],reachable:(Int)->Bool)throws->[String:Any] {
        guard activeConflicts.isEmpty else{throw ChengluError.message("仍有活动网络客户端或隧道，不能当作残留代理清理。")}
        guard !["ProxyAutoConfigEnable","ProxyAutoDiscoveryEnable"].contains(where:{(current[$0] as? NSNumber)?.boolValue==true}) else{throw ChengluError.message("PAC/自动发现的有效性不能安全判定，请在原软件中关闭。")}
        var next=current
        for kind in ["HTTP","HTTPS","SOCKS"] where (current[kind+"Enable"] as? NSNumber)?.boolValue==true {
            guard let host=current[kind+"Proxy"] as? String,["127.0.0.1","localhost"].contains(host),let port=current[kind+"Port"] as? Int,(1...65535).contains(port),!reachable(port) else{throw ChengluError.message("代理仍可连接或不是本机地址，未自动清理。")}
            next[kind+"Enable"]=0
        }
        return next
    }
    static func canUndo(created:Date,now:Date=Date())->Bool {(0...undoSeconds).contains(now.timeIntervalSince(created))}
}
