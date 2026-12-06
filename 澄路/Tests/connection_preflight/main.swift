import Foundation
import Darwin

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
        await model.prepareScreening(profile,target:.chatgpt)
        check("one-click preparation checks activation before network mutation",try guardBytes()==before && !model.screeningPreparing && model.screeningFailure==ScreeningBinding.guidance)
        model.scanProfile(profile,target:.youtube)
        check("retired target rejected without starting a worker",model.screeningTask==nil && model.screeningFailure=="请选择 Claude 或 ChatGPT。")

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
        let occupied=try BrowserLoopbackCheck(timeout:30);defer{occupied.cancel()}
        let occupiedPort=occupied.url.port!
        let ports=try PortCheck.availablePair(mixed:occupiedPort,controller:occupiedPort)
        check("occupied port is automatically avoided",ports.0 != occupiedPort && ports.1 != occupiedPort && ports.0 != ports.1)
        try PortCheck.requireAvailable(ports.0);try PortCheck.requireAvailable(ports.1)
        do{try PortCheck.requireAvailable(occupiedPort);fatalError("original listener was stopped")}catch{check("existing listener remains untouched",true)}
        let unchanged=try PortCheck.availablePair(mixed:ports.0,controller:ports.1)
        check("free configured ports remain stable",unchanged.0==ports.0 && unchanged.1==ports.1)
        model.activationChecked=true;model.clientActivated=true;model.activationDetail="fixture valid"
        await model.checkInitialActivation()
        check("view reappearance never re-reads a checked activation",model.clientActivated && model.activationDetail=="fixture valid" && !model.activationBusy)
        model.clientActivated=false;model.activationDetail="fixture denied"
        await model.checkInitialActivation()
        check("failed startup waits for explicit retry instead of a prompt loop",!model.clientActivated && model.activationDetail=="fixture denied")
        let processFixture="100 1 /app/Chenglu\n101 100 /app/ChengluHelper\n102 101 /app/mihomo\n103 999 /app/mihomo\n104 101 /other/mihomo"
        let owned=LocalEngineOwnership.inspect(processFixture,appPID:100,watcherPID:101,helperPath:"/app/ChengluHelper",enginePath:"/app/mihomo")
        check("only exact executable plus live parent chain is owned",owned.owned==[102])
        check("wrong watcher parent never establishes ownership",LocalEngineOwnership.inspect(processFixture,appPID:999,watcherPID:101,helperPath:"/app/ChengluHelper",enginePath:"/app/mihomo").owned.isEmpty)
        check("missing watcher never establishes ownership",LocalEngineOwnership.inspect(processFixture,appPID:100,watcherPID:nil,helperPath:"/app/ChengluHelper",enginePath:"/app/mihomo").owned.isEmpty)
        check("foreign same-name cores remain conflicts",!NetworkConflictPolicy.reasons(vpn:"",routes:"",processes:owned.processes,ownPID:100,ownTunnel:nil,ownedPIDs:owned.owned).isEmpty)
        let ownOnly=LocalEngineOwnership.inspect("101 100 /app/ChengluHelper\n102 101 /app/mihomo",appPID:100,watcherPID:101,helperPath:"/app/ChengluHelper",enginePath:"/app/mihomo")
        check("verified own core is not a conflict",NetworkConflictPolicy.reasons(vpn:"",routes:"",processes:ownOnly.processes,ownPID:100,ownTunnel:nil,ownedPIDs:ownOnly.owned).isEmpty)
        check("own core exemption never exempts active VPN",!NetworkConflictPolicy.reasons(vpn:"(Connected) external",routes:"",processes:ownOnly.processes,ownPID:100,ownTunnel:nil,ownedPIDs:ownOnly.owned).isEmpty)
        model.fullProtection=false;model.localNetworkConflicts=[];model.guardStatus.networkConflicts=["stale own mihomo"]
        check("local UI uses fresh local ownership evidence",model.displayNetworkConflicts?.isEmpty==true)
        model.fullProtection=true
        check("full protection retains root service conflict evidence",model.displayNetworkConflicts==["stale own mihomo"])
        check("browser checklist opens browser module",SetupGuidance.preparation("browser",managed:false ) == .browser)
        check("authorization checklist never sends users to subscription import",SetupGuidance.preparation("license",managed:false ) == .authorization)
        check("own subscription routes to configuration",SetupGuidance.preparation("exit",managed:false ) == .configuration)
        check("managed route opens merchant network",SetupGuidance.preparation("exit",managed:true ) == .network)
        for item in DoctorCatalog.ordinary {let remedy=SetupGuidance.diagnostic(item.0);check("action and next step for "+item.0,!remedy.title.isEmpty && !remedy.detail.isEmpty)}
        for id in ["engine","config","api","proxy","egress","conflicts","scope","leak"]{check("local diagnostic action "+id,!SetupGuidance.diagnostic(id).detail.isEmpty)}
        let selected=model.preferences.selectedProfileID,setupLine=model.selectedNode
        model.startupPreparationAttempted=true;model.setupDetail="completed once"
        await model.prepareAutomatically(firstLaunch:true)
        check("first-use preparation is not repeated by view appearance",model.setupDetail=="completed once" && !model.setupBusy)
        await model.performSetupAction(.browserSettings)
        check("browser action opens focused settings",model.setupDestination == .browser)
        check("navigation preserves fixed line and selected subscription",model.preferences.selectedProfileID==selected && model.selectedNode==setupLine)
        model.setupBusy=true;let destination=model.setupDestination
        await model.performSetupAction(.protection)
        check("parallel repair actions are blocked",model.setupDestination==destination)
        check("connecting is unavailable during preparation",!model.canRequestConnection)
        let activationBefore=model.activationDetail
        await model.connect()
        check("connect cannot race preparation or re-read credentials",model.activationDetail==activationBefore && !model.preparingConnection)
        model.setupBusy=false
        model.fullProtection=false;model.phase = .disconnected
        check("optional browser removed from preparation",!model.preparationItems.contains{$0.id=="browser"})
        check("not required items excluded from completion count",!model.preparationItems.contains{$0.state == .notRequired})
        check("timezone sync waits until connected",!model.preparationItems.contains{$0.id=="timezone"})
        model.phase = .connected;model.timezoneSyncDetail="同步未完成：查询失败"
        check("failed timezone sync remains actionable",model.preparationItems.first{$0.id=="timezone"}?.state == .attention)
        check("Beijing is display name only",ExitTimezone.displayName("Asia/Shanghai")=="北京时间（UTC+08:00）" && TimeZone(identifier:"Asia/Shanghai") != nil)
        let validLookup=Data(#"{"success":true,"ip":"8.8.8.8","timezone":{"id":"America/New_York"}}"#.utf8)
        check("valid timezone is parsed",try ExitTimezone.parseLookup(validLookup,expectedIP:"8.8.8.8")=="America/New_York")
        do{_ = try ExitTimezone.parseLookup(validLookup,expectedIP:"1.1.1.1");fatalError("mismatched exit accepted")}catch{check("mismatched exit cannot change timezone",true)}
        for payload in [#"{"success":false}"#,#"{"success":true,"ip":"8.8.8.8","timezone":{"id":"Invalid/Zone"}}"#] {
            do{_ = try ExitTimezone.parseLookup(Data(payload.utf8),expectedIP:"8.8.8.8");fatalError("invalid timezone accepted")}catch{check("failed or invalid lookup cannot change timezone",true)}
        }
        model.timezoneSessionKey=model.timezoneConnectionKey;model.timezoneSyncDetail="manual choice"
        await model.synchronizeExitTimezone()
        check("same session preserves manual timezone without querying",model.timezoneSyncDetail=="manual choice")
        model.fullProtection=true;model.phase = .connected
        model.guardStatus=GuardStatus();model.guardStatus.installed=true
        model.guardStatus.owner=getuid();model.guardStatus.phase="protected"
        model.guardStatus.networkConflicts=["mihomo（PID 123）"]
        model.guardStatus.networkConflictCheckedAt=Date();model.guardStatusReadable=true
        check("conflict overrides connected headline",model.connectionTitle=="网络冲突，阻断未确认")
        check("conflict detail admits network may remain available",model.statusDetail.contains("仍可能联网"))
        model.guardStatus.phase="blocked";model.guardStatus.firewallLoaded=true;model.guardStatus.ipv6Blocked=true
        check("confirmed block requires daemon evidence",model.conflictBlockConfirmed && model.connectionTitle=="网络冲突，公网已阻断")
        model.guardStatus.networkConflictCheckedAt=Date().addingTimeInterval(-11)
        check("stale block evidence never claims current blocking",!model.conflictBlockConfirmed)
        model.guardStatus.networkConflictCheckedAt=Date();model.guardStatusReadable=false
        check("unreachable daemon never claims blocking",!model.conflictBlockConfirmed)
        model.guardStatusReadable=true;model.guardStatus.owner=getuid()+1
        check("foreign guard cannot claim this users blocking",!model.conflictBlockConfirmed)
        model.guardStatus=GuardStatus();model.fullProtection=false;model.localNetworkConflicts=[]
        check("legacy connected mode is visibly not full protection",model.connectionTitle=="旧版代理连接，未全机防护")
        let pidReasons=NetworkConflictPolicy.reasons(vpn:"",routes:"",processes:"123 /test/mihomo",ownPID:1,ownTunnel:nil)
        check("conflict identifies precise process PID",pidReasons.first?.contains("PID 123")==true)
        check("WebRTC failure offers repair, not just repeat",SetupGuidance.diagnostic("L6").action == .browserRepair)
        check("IPv6 result offers repair",SetupGuidance.diagnostic("L7").action == .browserRepair)
        check("missing IPv6 enforcement offers repair",SetupGuidance.diagnostic("browser-ipv6-policy").action == .browserRepair)
        model.diagnosticRepairBusy=true;model.diagnosticRepairDetail="active run"
        let oldReports=model.doctorReports.count
        await model.resolveDiagnostics()
        await model.diagnose()
        await model.runSecurityCheck(automatic:true)
        await model.browserSecurityCheck()
        await model.deepSecurityCheck()
        check("batch excludes duplicate and background checks",model.doctorReports.count==oldReports && model.diagnosticRepairDetail=="active run")
        check("batch locks connection and configuration controls",!model.canRequestConnection && model.configurationLocked && model.diagnosticActionsDisabled)
        model.diagnosticRepairBusy=false
        let exited=try await Runner.run("/usr/bin/true",[],timeout:2)
        check("completed child returns without another run-loop wait",exited.status==0)
        let timeoutStart=Date()
        do{_ = try await Runner.run("/bin/sleep",["5"],timeout:0.1);fatalError("timeout not enforced")}
        catch{check("timed out child cannot stall diagnostics",Date().timeIntervalSince(timeoutStart)<3)}
        // Exercise the production browser action using only injected status and opening effects.
        model.screeningBusy=false;model.screeningPreparing=false;model.screeningBrowserBusy=false;model.diagnosticRepairBusy=false;model.guardBusy=false;model.importBusy=false;model.setupBusy=false;model.working=false;model.phase = .connected
        model.profiles=[profile];model.preferences.selectedProfileID=profile.id;model.selectedNode="节点 / browser fixture"
        try PrivateFiles.write(source,to:Paths.profiles.appendingPathComponent(profile.fileName))
        let browserRow=NodeScreeningResult(id:"fixture-browser",name:"browser fixture",verdict:.unknown,reason:"HTTP 403",ipv4:"8.8.8.8",country:"US",latencies:[0.1,0.1,0.1],httpStatus:403)
        let browserReport=NodeScreeningReport(profileID:profile.id,sourceDigest:NodeScreeningPolicy.digest(source),target:.chatgpt,measuredAt:Date(),results:[browserRow])
        model.screeningReport=browserReport;model.guardStatus=GuardStatus();model.guardStatus.owner=getuid();model.guardStatus.phase="protected";model.guardStatus.installed=true;model.guardStatus.firewallLoaded=true;model.guardStatus.ipv6Blocked=true;model.guardStatus.exitIPv4="8.8.8.8";model.guardStatus.checkedAt=Date();model.guardStatusReadable=true
        var opened=[URL]()
        let effects=ScreeningBrowserEffects(refresh:{_ in},open:{opened.append($0);return true})
        await model.openScreeningBrowser(browserRow,report:browserReport,effects:effects)
        check("browser action opens exactly the report's official target",opened.map(\.absoluteString)==["https://chatgpt.com/"] && model.screeningBrowserVisit?.rowID==browserRow.id)
        check("opening browser alone never records a successful check",model.browserCheck(browserRow,report:browserReport)==nil)
        await model.confirmScreeningBrowser(browserRow,report:browserReport,accessible:true,effects:effects)
        check("confirmed browser outcome persists separately",model.browserCheck(browserRow,report:browserReport)?.accessible==true && FileManager.default.fileExists(atPath:model.screeningBrowserFile(profile.id).path))
        check("manual outcome never changes signed or automatic verdict",model.screeningReport?.results.first?.verdict == .unknown && model.reputationExits(browserReport).isEmpty)
        await model.openScreeningBrowser(browserRow,report:browserReport,effects:effects)
        model.guardStatus.generation=UUID().uuidString
        await model.confirmScreeningBrowser(browserRow,report:browserReport,accessible:false,effects:effects)
        check("changed session rejects confirmation instead of overwriting success",model.screeningBrowserVisit==nil && model.browserCheck(browserRow,report:browserReport)?.accessible==true && model.screeningFailure?.contains("验证期间")==true)
        let failing=ScreeningBrowserEffects(refresh:{_ in},open:{_ in false})
        await model.openScreeningBrowser(browserRow,report:browserReport,effects:failing)
        check("browser launch failure gives retry guidance without a pending visit",model.screeningBrowserVisit==nil && model.screeningFailure?.contains("默认浏览器")==true)
        model.selectedNode="节点 / unrelated"
        let beforeOpens=opened.count
        await model.openScreeningBrowser(browserRow,report:browserReport,effects:effects)
        check("a different line cannot borrow the report's browser validation",opened.count==beforeOpens && model.screeningBrowserVisit==nil)
        model.screeningBrowserBusy=true
        check("browser transition locks line switching and prepared selection",!model.canSelectLine && !model.screeningSelectionAllowed)
        model.screeningBrowserBusy=false
        model.fullProtection=true;model.phase = .connected;model.selectedNode="节点 / browser fixture";model.guardStatus.checkedAt=Date();model.doctorReports=[];model.currentReportID=nil;model.diagnostics=[]
        let diagnosticEffects=BrowserDiagnosticEffects(capture:{_,_ in ["ipv4":"8.8.8.8","ipv6":"","candidates":["candidate:1 1 udp 100 8.8.8.8 99 typ srflx"],"webrtcState":"complete","userAgent":"fixture"]},refresh:{_ in},policy:{_ in (true,true,"fixture policy active")})
        await model.browserSecurityCheck(bundleID:"com.google.Chrome",effects:diagnosticEffects)
        let completedID=model.currentReportID
        check("browser round-trip writes a new report and releases busy state",completedID != nil && !model.working && model.latestBrowserDiagnostic?.completedAt != nil)
        check("matching WebRTC evidence is no longer permanently unknown",model.diagnostics.first{$0.id=="L6"}?.verdict == .pass)
        check("IPv6 unavailable observation stays explicitly inconclusive",model.diagnostics.first{$0.id=="L7"}?.execution == .inconclusive)
        check("selected browser policy is read back as a distinct result",model.diagnostics.first{$0.id=="P7"}?.verdict == .pass)
        let failingDiagnostic=BrowserDiagnosticEffects(capture:{_,_ in throw ChengluError.message("fixture callback timed out")},refresh:{_ in},policy:{_ in (true,false,"")})
        await model.browserSecurityCheck(bundleID:"com.google.Chrome",effects:failingDiagnostic)
        check("failed attempt replaces displayed stale report",model.currentReportID != completedID && model.diagnostics.count==1 && model.diagnostics[0].execution == .blocked && model.browserCheckProgress.contains("fixture callback timed out") && !model.working)
        check("previous successful report remains only in history",model.doctorReports.contains{$0.id==completedID})
        var installed=false,installCalls=0,retests=0
        let repairEffects=BrowserRepairEffects(prepare:{_ in true},policy:{_ in (true,installed)},install:{installCalls+=1},test:{m,id in retests+=1;await m.browserSecurityCheck(bundleID:id,withinRepair:true,effects:diagnosticEffects)})
        let beforeRepair=model.currentReportID
        await model.repairBrowserProtection(bundleID:"com.google.Chrome",effects:repairEffects)
        check("missing policy prepares installation and waits instead of pretending repaired",model.browserRepairAwaitingInstall && installCalls==1 && retests==0 && model.currentReportID==beforeRepair && !model.diagnosticRepairBusy)
        await model.repairBrowserProtection(resuming:true,effects:repairEffects)
        check("continue requires real policy readback, not a user checkbox",model.browserRepairAwaitingInstall && installCalls==1 && retests==0 && model.browserRepairDetail.contains("还未读到"))
        installed=true
        await model.repairBrowserProtection(resuming:true,effects:repairEffects)
        check("installed policy resumes actual test and updates result",!model.browserRepairAwaitingInstall && retests==1 && model.currentReportID != beforeRepair && model.browserRepairDetail.contains("复检结束"))
        let skipped=BrowserRepairEffects(prepare:{_ in true},policy:{_ in (true,true)},install:{},test:{_,_ in})
        await model.repairBrowserProtection(bundleID:"com.google.Chrome",effects:skipped)
        check("repair cannot report an old scan as its own completion",model.browserRepairDetail.contains("没有生成新报告"))
        print("\(count) connection preflight checks passed")
    }
}
