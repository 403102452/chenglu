import Foundation

/// A menu never turns a cached or foreign daemon state into a protection claim.
struct TrayStatus {
    let title:String
    let canSelectLine:Bool
    let canPause:Bool
    let canResume:Bool
    let canStop:Bool
    let showsTraffic:Bool
    init(_ status:GuardStatus,reachable:Bool,busy:Bool,owner:UInt32,now:Date=Date()) {
        let ours=reachable && status.installed && status.owner==owner
        let conflictsFresh=status.networkConflicts?.isEmpty==true && status.networkConflictCheckedAt.map{$0<=now.addingTimeInterval(5) && now.timeIntervalSince($0)<=10}==true
        let protected=ours && status.mode=="protected" && PreparationPolicy.connection(status,reachable:reachable,now:now) == .ready && conflictsFresh
        canSelectLine=protected && !busy
        canPause=protected && !busy
        canResume=ours && ["paused","blocked"].contains(status.phase) && !busy
        canStop=ours && status.phase != "idle" && !busy
        showsTraffic=protected && !busy
        if !reachable {title="防护状态未确认"}
        else if status.phase=="idle" {title="尚未连接"}
        else if !ours {title="防护状态不属于当前用户"}
        else if protected {title="全局出口已连接"}
        else if status.phase=="paused" {title=status.mode=="wifi-login" ? "Wi-Fi 认证暂停" : "防护已暂停"}
        else if status.phase=="blocked" {title="出口不可用，保持阻断"}
        else if status.phase=="preactivation" {title="等待开通，公网阻断待核验"}
        else if ["starting","transitioning","recovering","restoring"].contains(status.phase) {title="防护状态正在切换"}
        else {title="防护状态未确认"}
    }
}
