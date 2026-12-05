import Foundation

@main struct ConnectionPreflightTests {
    @MainActor static func main() async throws {
        guard ProcessInfo.processInfo.environment["CHENGLU_HOME"]?.contains("connection-preflight-") == true else {fatalError("isolated home required")}
        let model=AppModel(startBackgroundTasks:false)
        model.needsRecovery=false;model.phase = .disconnected
        let profile=Profile(id:UUID(),name:"隔离美国测试",source:"fixture",updatedAt:Date(),isSubscription:false)
        let source=Data("proxies: []\n".utf8)
        try PrivateFiles.write(source,to:Paths.profiles.appendingPathComponent(profile.fileName))
        model.profiles=[profile];model.preferences.selectedProfileID=profile.id;model.save()
        var count=0
        func check(_ name:String,_ value:Bool){guard value else{fatalError(name)};count+=1;print("PASS "+name)}
        func guardBytes()throws->Data{let e=JSONEncoder();e.outputFormatting = .sortedKeys;return try e.encode(model.guardStatus)}
        let optionsFile=Paths.root.appendingPathComponent("protection-options.json")
        func verifyPreparation(_ name:String)async throws {
            let before=try guardBytes(),options=try Data(contentsOf:optionsFile),phase=model.phase
            model.requestedScreeningProfile=nil;model.errorMessage=nil
            check(name+" offers preparation",model.canRequestConnection && !model.canConnect && model.connectionActionTitle=="请先激活客户端")
            await model.connect()
            check(name+" requests activation without touching network",model.requestedScreeningProfile==nil && model.activationChecked && model.activationDetail.contains("激活码"))
            check(name+" leaves session and options untouched",try guardBytes()==before && Data(contentsOf:optionsFile)==options && model.phase==phase && !model.guardBusy)
            check(name+" does not queue failure alert",model.errorMessage==nil)
        }
        try await verifyPreparation("missing report while idle")
        model.guardStatus.installed=true;model.guardStatus.mode="preactivation";model.guardStatus.phase="preactivation"
        model.guardStatus.firewallLoaded=true;model.guardStatus.ipv6Blocked=true
        try await verifyPreparation("missing report under preactivation")
        let expired=NodeScreeningReport(profileID:profile.id,sourceDigest:NodeScreeningPolicy.digest(source),target:.claude,measuredAt:Date().addingTimeInterval(-86401),results:[])
        try PrivateFiles.write(JSONEncoder().encode(expired),to:model.screeningFile(profile.id))
        check("expired report explained",model.profileScreeningSummary(profile).badge=="体检待更新" && model.profileScreeningSummary(profile).ready)
        try await verifyPreparation("expired report")
        let changed=NodeScreeningReport(profileID:profile.id,sourceDigest:NodeScreeningPolicy.digest(Data("other".utf8)),target:.claude,measuredAt:Date(),results:[])
        try PrivateFiles.write(JSONEncoder().encode(changed),to:model.screeningFile(profile.id))
        try await verifyPreparation("subscription changed")
        let unsigned=NodeScreeningReport(profileID:profile.id,sourceDigest:NodeScreeningPolicy.digest(source),target:.claude,measuredAt:Date(),results:[])
        try PrivateFiles.write(JSONEncoder().encode(unsigned),to:model.screeningFile(profile.id))
        try await verifyPreparation("no admitted exit")
        let before=try guardBytes()
        model.scanProfile(profile,target:.claude)
        check("missing binding shown inside screening",model.screeningFailure==ScreeningBinding.guidance && model.errorMessage==nil)
        check("missing binding launches no scan",model.screeningTask==nil && !model.screeningBusy && !model.importBusy)
        check("missing binding preserves blocking state",try guardBytes()==before)
        model.screeningBusy=true;model.requestedScreeningProfile=nil
        await model.connect()
        check("active scan cannot race connection",!model.canRequestConnection && model.requestedScreeningProfile==nil)
        model.screeningBusy=false
        model.guardStatus.mode="protected";model.guardStatus.phase="blocked";model.guardStatus.label="原出口"
        let other=Profile(id:UUID(),name:"原出口",source:"fixture",updatedAt:Date(),isSubscription:false)
        model.profiles.append(other);model.preferences.selectedProfileID=other.id;model.save()
        await model.switchProtectedProfile(profile)
        check("failed preparation retains original profile",model.preferences.selectedProfileID==other.id && model.guardStatus.label=="原出口" && model.guardStatus.firewallLoaded)
        check("unactivated switch requires activation without scanning",model.requestedScreeningProfile==nil && model.activationDetail.contains("激活码"))
        model.guardStatus=GuardStatus();model.phase = .disconnected;model.screeningBusy=false;model.guardBusy=false;model.importBusy=false
        model.preferences.selectedProfileID=profile.id
        let line="节点 / fixture A"
        model.preparedLines[profile.id]=[line]
        model.choosePreparedLine(line,profile:profile)
        check("offline explicit selection is persisted on its profile",model.profiles.first{$0.id==profile.id}?.selectedLine==line)
        model.choosePreparedLine("节点 / unadmitted",profile:profile)
        check("offline selection rejects lines outside admitted pool",model.profiles.first{$0.id==profile.id}?.selectedLine==line)
        let context=SpeedContext(profileID:profile.id,node:line,generation:"fixture",port:18790)
        let down=try SpeedTestPolicy.sample(status:0,output:"5000000 2.5 200",context:context)
        let up=try SpeedTestPolicy.sample(status:0,output:"5000000 4 200",context:context,direction:.upload)
        model.speedHistory=[down,up]
        check("per-line history separates upload and download",model.latestSpeed(node:line,direction:.download)?.seconds==2.5 && model.latestSpeed(node:line,direction:.upload)?.seconds==4)
        check("disconnected samples are explicitly historical",model.speedLabel(node:line,direction:.download).hasPrefix("历史"))
        check("untested line does not inherit another line speed",model.latestSpeed(node:"节点 / B",direction:.upload)==nil)
        model.preferences.selectedProfileID=UUID()
        check("another profile cannot inherit speed results",model.latestSpeed(node:line,direction:.download)==nil)
        model.preferences.selectedProfileID=profile.id
        let basic=NodeScreeningResult(id:"fixture",name:"fixture",verdict:.passed,reason:"basic only",ipv4:"8.8.8.8",country:"US",latencies:[0.1,0.1,0.1],httpStatus:200)
        let unsignedReport=NodeScreeningReport(profileID:profile.id,sourceDigest:NodeScreeningPolicy.digest(source),target:.claude,measuredAt:Date(),results:[basic])
        check("UI does not label unsigned basic success usable",model.admission(basic,report:unsignedReport) == .unknown)
        print("\(count) connection preflight checks passed")
    }
}
