import Foundation

/// Memory-only ownership: a daemon restart invalidates every previous job.
/// IPC peer authorization remains the daemon's responsibility.
struct ProtectedScreeningSession {
    let id:UUID
    let profileID:UUID
    let sourceDigest:String
    let target:ScreeningTarget
    let startedAt:Date
    private(set) var cancelled=false
    private(set) var cleanupPending=true

    init(id:String,profileID:String,sourceDigest:String,target:ScreeningTarget = .claude,now:Date=Date())throws {
        guard let id=UUID(uuidString:id),let profile=UUID(uuidString:profileID),sourceDigest.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else{throw ChengluError.message("探测任务标识无效。")}
        guard ScreeningTarget.supported.contains(target) else{throw ChengluError.message("请选择 Claude 或 ChatGPT。") }
        self.target=target
        self.id=id;self.profileID=profile;self.sourceDigest=sourceDigest;self.startedAt=now
    }
    func require(_ requested:String?)throws {
        guard requested.flatMap(UUID.init(uuidString:))==id else{throw ChengluError.message("探测任务已改变或后台已重启，请重新检测。")}
    }
    mutating func cancel(){cancelled=true}
    mutating func didCleanup(){cleanupPending=false}
    func validate(_ object:[String:Any],now:Date=Date())throws->[String:Any] {
        try require(object["jobID"] as? String)
        guard !cancelled,object["running"] as? Bool==false else{throw ChengluError.message("探测已取消或尚未完成，未应用报告。")}
        if let raw=object["report"] {
            let report=try JSONDecoder().decode(NodeScreeningReport.self,from:JSONSerialization.data(withJSONObject:raw))
            guard report.schema==1,report.profileID==profileID,report.sourceDigest==sourceDigest,report.target == target,report.measuredAt>=startedAt,report.measuredAt<=now else{throw ChengluError.message("探测报告与本次任务不一致。")}
        }else if object["error"] as? String == nil{throw ChengluError.message("探测没有返回报告。")}
        return object
    }
}

/// Always withdraw a temporary resolver exception, including partial setup failure.
enum ClosedResolution {
    static func run<T>(open:()throws->Void,resolve:()throws->T,close:()throws->Void)throws->T {
        let value:T
        do{try open();value=try resolve()}catch{let cause=error;try close();throw cause}
        try close();return value
    }
}

enum ScreeningInteractionPolicy {
    static func canSelect(storageWritable:Bool,busy:Bool,active:Bool,phase:String)->Bool {
        storageWritable && !busy && (!active || ["preactivation","blocked"].contains(phase))
    }
}
