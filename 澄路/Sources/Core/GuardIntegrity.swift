import Foundation

// This schedule is independent of exit health and wall-clock changes. The caller
// performs OS readback and contains failures; a successful check is not a leak test.
struct FirewallWatchdog {
    private var lastCheck:Double?
    static let interval:Double = 10
    mutating func inspect(desired:String,now:Double,verify:()throws->Bool)throws->Bool {
        guard desired != "idle" else{lastCheck=nil;return false}
        guard now.isFinite else{throw ChengluError.message("防护巡检时钟不可用。")}
        if let lastCheck,now>=lastCheck,now-lastCheck<Self.interval{return false}
        lastCheck=now
        guard try verify() else{throw ChengluError.message("系统防护规则已变化，正在收紧连接；需要重新验证防护。")}
        return true
    }
}

enum DNSRecoveryPolicy {
    typealias Configurations = [String:[String:Any]]
    static func snapshots(original:Data?,applied:Data?)throws->(Configurations,Configurations) {
        if original==nil && applied==nil{return ([:],[:])}
        guard let original,let applied,
              let old=try PropertyListSerialization.propertyList(from:original,format:nil) as? Configurations,
              let owned=try PropertyListSerialization.propertyList(from:applied,format:nil) as? Configurations,
              Set(old.keys)==Set(owned.keys),
              owned.values.allSatisfy({($0["ServerAddresses"] as? [String])==["127.0.0.1"]})
        else{throw ChengluError.message("DNS恢复记录不完整，已保留记录和防护，请使用恢复工具检查。")}
        return (old,owned)
    }
    static func restoration(original:Data?,applied:Data?,current:Configurations)throws->Configurations {
        let (old,owned)=try snapshots(original:original,applied:applied)
        var result=Configurations()
        for (id,saved) in old {
            guard var now=current[id],let expected=owned[id],
                  (now["ServerAddresses"] as? NSArray)?.isEqual(expected["ServerAddresses"])==true else{continue}
            // Preserve unrelated edits, and do not overwrite another client's DNS.
            now["ServerAddresses"]=saved["ServerAddresses"];result[id]=now
        }
        return result
    }
    static func verify(expected:Configurations,actual:Configurations)throws {
        guard expected.allSatisfy({id,value in
            guard let found=actual[id] else{return false}
            return (value as NSDictionary).isEqual(to:found)
        }) else{throw ChengluError.message("DNS写入后读回不一致，恢复记录与防护仍保留。")}
    }
}
