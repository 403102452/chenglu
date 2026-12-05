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
            check(name+" offers preparation",model.canRequestConnection && !model.canConnect && model.connectionActionTitle=="检测并锁定出口")
            await model.connect()
            check(name+" opens selected profile",model.requestedScreeningProfile?.id==profile.id)
            check(name+" leaves session and options untouched",try guardBytes()==before && Data(contentsOf:optionsFile)==options && model.phase==phase && !model.guardBusy)
            check(name+" does not queue failure alert",model.errorMessage==nil)
        }
        try await verifyPreparation("missing report while idle")
        model.guardStatus.installed=true;model.guardStatus.mode="preactivation";model.guardStatus.phase="preactivation"
        model.guardStatus.firewallLoaded=true;model.guardStatus.ipv6Blocked=true
        try await verifyPreparation("missing report under preactivation")
        let expired=NodeScreeningReport(profileID:profile.id,sourceDigest:NodeScreeningPolicy.digest(source),target:.claude,measuredAt:Date().addingTimeInterval(-86401),results:[])
        try PrivateFiles.write(JSONEncoder().encode(expired),to:model.screeningFile(profile.id))
        check("expired report explained",model.profileScreeningSummary(profile).badge=="报告已过期")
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
        check("switch requests target preparation",model.requestedScreeningProfile?.id==profile.id)
        print("\(count) connection preflight checks passed")
    }
}
