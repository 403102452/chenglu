import Foundation
import Darwin

enum CaptivePolicy {
    static let duration:TimeInterval = 600
    static func continuousSeconds()->Double {
        var info=mach_timebase_info_data_t();mach_timebase_info(&info)
        return Double(mach_continuous_time())*Double(info.numer)/Double(info.denom)/1_000_000_000
    }
    static func validateResolvers(_ addresses:[String])throws {
        guard !addresses.isEmpty,addresses.count<=8,Set(addresses).count==addresses.count,addresses.allSatisfy({ip in
            guard IPv4.isAddress(ip),let first=Int(ip.split(separator:".")[0]) else{return false}
            return first>0 && first<224 && first != 127 && !ip.hasPrefix("198.18.") && !ip.hasPrefix("198.19.")
        }) else{throw ChengluError.message("认证网络没有可用的IPv4 DNS，未开放临时联网。")}
    }
    static func expired(until:Date?,deadline:Double?,now:Date,continuousNow:Double)->Bool {
        guard let until,let deadline,deadline.isFinite,continuousNow.isFinite else{return true}
        return now>=until || continuousNow>=deadline
    }
}
