import Foundation

/// A user observation is separate from the automated probe and signed reputation.
struct ScreeningBrowserVisit:Equatable {
    let reportID:UUID
    let rowID:String
    let generation:String
    let openedAt:Date
}
struct ScreeningBrowserCheck:Codable {
    let reportID:UUID
    let rowID:String
    let target:ScreeningTarget
    let ipv4:String
    let confirmedAt:Date
    let accessible:Bool

    func matches(_ report:NodeScreeningReport,row:NodeScreeningResult,now:Date=Date())->Bool {
        reportID==report.id && rowID==row.id && target==report.target && ipv4==row.ipv4 && confirmedAt>=report.measuredAt && confirmedAt<=now && now.timeIntervalSince(confirmedAt)<=ReputationRenewalPolicy.lifetime
    }
}
enum ScreeningBrowserPolicy {
    static func ready(report:NodeScreeningReport,row:NodeScreeningResult,source:Data,profileID:UUID?,line:String,status:GuardStatus,readable:Bool,owner:UInt32,now:Date=Date())->Bool {
        guard ScreeningTarget.supported.contains(report.target),report.results.contains(where:{$0.id==row.id}),report.current(source:source,profileID:profileID ?? UUID(),now:now),row.transportAvailable,
              line=="节点 / "+row.name,readable,status.owner==owner,status.phase=="protected",status.firewallLoaded,status.ipv6Blocked,status.exitIPv4==row.ipv4,
              let checked=status.checkedAt,(0...90).contains(now.timeIntervalSince(checked)) else{return false}
        return true
    }
    static func canConfirm(_ visit:ScreeningBrowserVisit,report:NodeScreeningReport,row:NodeScreeningResult,generation:String,now:Date=Date())->Bool {
        visit.reportID==report.id && visit.rowID==row.id && visit.generation==generation && (0...900).contains(now.timeIntervalSince(visit.openedAt))
    }
}
