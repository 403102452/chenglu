import Foundation
import Darwin

/// Fixed-path, root-private probe worker. It never accepts caller executable paths,
/// probe URLs, or an unauthenticated proxy listener. PF grants only node endpoints.
enum ProtectedScreeningWorker {
    static var folder:URL{GuardPaths.runtime.appendingPathComponent("screening")}
    static var input:URL{folder.appendingPathComponent("request.json")}
    static var result:URL{folder.appendingPathComponent("result.json")}
    @MainActor static func run()async throws {
        guard getuid()==0,geteuid()==0,getppid()>1,UpdateLaunch.processPath(getppid())==GuardPaths.helper.path,getgrgid(PFPolicy.screeningGID)==nil else{throw ChengluError.message("探测进程身份不正确。")}
        try GuardPaths.ensureRootDirectory(folder)
        let attributes=try FileManager.default.attributesOfItem(atPath:input.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,(attributes[.ownerAccountID] as? NSNumber)?.intValue==0,(attributes[.posixPermissions] as? NSNumber)?.intValue==0o600 else{throw ChengluError.message("探测请求归属不正确。")}
        let data=try Data(contentsOf:input)
        // The device bearer is needed only in memory during this worker.
        try FileManager.default.removeItem(at:input)
        guard data.count<=GuardIPC.maximum,let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],let job=object["jobID"] as? String,UUID(uuidString:job) != nil,let raw=object["nodes"] as? [[String:Any]],let profile=object["profileID"] as? String,let profileID=UUID(uuidString:profile),let digest=object["sourceDigest"] as? String,let identities=object["identities"] as? [String:String] else{throw ChengluError.message("探测请求无效。")}
        guard raw.count<=256,let excludedRaw=object["excluded"] else{throw ChengluError.message("探测请求超限。")}
        let excluded=try JSONDecoder().decode([NodeScreeningResult].self,from:JSONSerialization.data(withJSONObject:excludedRaw))
        guard excluded.count+raw.count<=256 else{throw ChengluError.message("探测请求超限。")}
        let nodes=try raw.map{try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":[$0]]))[0]}
        guard nodes.allSatisfy({($0["server"] as? String).map(IPv4.isAddress)==true}) else{throw ChengluError.message("保护态探测仅接受已解析的 IPv4 节点。")}
        guard let target=ScreeningTarget(rawValue:object["target"] as? String ?? "claude"),ScreeningTarget.supported.contains(target) else{throw ChengluError.message("检测目标无效。") }
        let management=try object["management"].map{try JSONDecoder().decode(ScreeningManagement.self,from:JSONSerialization.data(withJSONObject:$0))}
        try management?.validate()
        var group=gid_t(PFPolicy.screeningGID)
        guard setgroups(1,&group)==0,setgid(group)==0 else{throw ChengluError.message("无法设置探测专用身份。")}
        let parent=getppid()
        let monitor=Task.detached{while !Task.isCancelled{try? await Task.sleep(nanoseconds:500_000_000);if getppid() != parent{kill(getpid(),SIGTERM)}}};defer{monitor.cancel()}
        do {
            let report=try await nodes.isEmpty ? NodeScreeningReport(profileID:profileID,sourceDigest:digest,target:target,measuredAt:Date(),results:[]) : NodeScreeningRunner.run(nodes:nodes,source:data,profileID:profileID,target:target,engine:GuardPaths.engine,helper:GuardPaths.helper,root:folder,protectedWorker:true,reportID:UUID(uuidString:job)!,sourceDigest:digest,management:management){_,_ in}
            let rows=report.results.map{row in NodeScreeningResult(id:identities[row.id] ?? row.id,name:row.name,verdict:row.verdict,reason:row.reason,ipv4:row.ipv4,country:row.country,latencies:row.latencies,httpStatus:row.httpStatus)}
            let final=NodeScreeningReport(id:report.id,profileID:profileID,sourceDigest:digest,target:target,measuredAt:Date(),results:rows+excluded,reputation:report.reputation)
            let object=try JSONSerialization.jsonObject(with:JSONEncoder().encode(final))
            try GuardPaths.write(JSONSerialization.data(withJSONObject:["jobID":job,"running":false,"report":object]),to:result)
        }catch{try GuardPaths.write(JSONSerialization.data(withJSONObject:["jobID":job,"running":false,"error":"保护态节点探测未完成，请重试或更换订阅。"]),to:result)}
    }
}
