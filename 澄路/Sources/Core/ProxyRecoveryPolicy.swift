import Foundation

enum LaunchServicePresence {
    static func registered(code:Int32,output:String,label:String,domain:String="system")throws->Bool {
        if code==0{return true}
        // Observed launchctl print result on this Mac for a missing system job.
        // Permissions, invalid domains and communication failures are unknown.
        let lines=output.components(separatedBy:.newlines).map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty}
        let absent="Could not find service \""+label+"\" in domain for "+domain
        if code==113,lines==["Bad request.",absent] || lines==[absent]{return false}
        throw ChengluError.message("无法确认系统服务是否已停止，未继续安装或清理。")
    }
}

enum ProxyRecoveryPolicy {
    static func restoration(saved:[String:[String:Any]],current:[String:[String:Any]],port:Int)throws->[String:[String:Any]] {
        guard (1024...65535).contains(port) else{throw ChengluError.message("系统代理备份端口不正确。")}
        var values=[String:[String:Any]]()
        // Validate every snapshot before making any system write. A missing
        // network service may have been removed; malformed data is not absence.
        for (id,pair) in saved {
            guard !id.isEmpty,let original=pair["original"] as? [String:Any],let applied=pair["applied"] as? [String:Any],ProxyPlan.isFullyApplied(applied,port:port) else{throw ChengluError.message("系统代理备份不完整，未清理恢复记录。")}
            if let present=current[id] {values[id]=ProxyPlan.restore(original:original,applied:applied,current:present)}
        }
        return values
    }
    static func verify(expected:[String:[String:Any]],actual:[String:[String:Any]])throws {
        for (id,value) in expected {
            guard let present=actual[id],NSDictionary(dictionary:value).isEqual(to:present) else{throw ChengluError.message("系统代理恢复读回不一致，备份保留，请使用恢复工具重试。")}
        }
    }
}

/// Ordered removal effects shared by the real privileged helper and isolated
/// failure tests. Cleanup is unreachable until offline restoration is verified.
struct ServiceRemoval {
    let validate:()throws->Void
    let stop:()throws->Void
    let restore:()throws->Void
    let verifyRestored:()throws->Void
    let removeRegistration:()throws->Void
    let removeSocket:()throws->Void
    let removeFiles:()throws->Void
    let verifyRemoved:()throws->Void
    func run()throws {
        try validate();try stop();try restore();try verifyRestored()
        try removeRegistration();try removeSocket();try removeFiles();try verifyRemoved()
    }
}
