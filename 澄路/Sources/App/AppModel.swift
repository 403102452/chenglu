import SwiftUI
import Combine
import UserNotifications
import ServiceManagement

@MainActor
final class AppModel: ObservableObject {
    let browserPolicyGuide=BrowserPolicyGuideModel()
    @Published var browserCheckProgress=""
    @Published var browserRepairDetail=""
    @Published var browserRepairAwaitingInstall=false
    var browserRepairBundleID:String?
    var lastDiagnosticBrowserBundleID:String?
    var browserCheckCancel:(()->Void)?
    @Published var activeDiagnostic:DiagnosticExperience?
    @Published var diagnosticRepairBusy=false
    @Published var diagnosticRepairDetail=""
    @Published var setupBusy=false
    @Published var setupDetail="首次进入会自动检查基础环境；连接时完成网络配置与实测。"
    @Published var setupDestination:SetupDestination?
    @Published var setupHelpID:String?
    @Published var setupNavigationID=UUID()
    var startupPreparationAttempted=false
    var automaticDeepCheckStarted=false
    @Published var clientActivated=false
    @Published var showProxyConflict=false
    @Published var proxyConflictDetail=""
    @Published var conflictingApps:[NSRunningApplication]=[]
    @Published var resolvingProxyConflict=false
    @Published var conflictExitAttempted=false
    @Published var activationChecked=false
    @Published var activationBusy=false
    @Published var activationNeedsCredentialAccess=false
    @Published var activationDetail="正在检查客户端授权…"
    var activationRetryCode=""
    var activationRequestDate=Date.distantPast
    var activationRequestID=UUID().uuidString
    lazy var coverage=ClaudeCoverageModel(dependencies:.live)
    @Published var businessSection="account"
    @Published var businessNavigationID=UUID()
    @Published var networkRiskAction:NetworkRiskAction?
    @Published var requestedPauseMinutes:Int? {didSet{if let minutes=requestedPauseMinutes{networkRiskAction = .pause(minutes)}}}
    @Published var phase: ConnectionPhase = .disconnected {didSet{if !phase.isConnected{cancelSpeedMeasurement(reason:"连接状态改变，测速已取消。")}}}
    @Published var profiles: [Profile] = []
    @Published var preferences = Preferences() {didSet{if preferences.selectedProfileID != oldValue.selectedProfileID || preferences.mixedPort != oldValue.mixedPort{cancelSpeedMeasurement(reason:"出口或端口改变，测速已取消。")}}}
    @Published var nodes: [NodeInfo] = []
    @Published var selectedNode = ConfigFactory.automatic
    @Published var actualNode = "" {didSet{if actualNode != oldValue{cancelSpeedMeasurement(reason:"线路改变，测速已取消。")}}}
    @Published var events: [EventRecord] = []
    @Published var diagnostics: [Diagnostic] = []
    @Published var uploadRate = 0.0
    @Published var downloadRate = 0.0
    @Published var uploadTotal: Int64 = 0
    @Published var downloadTotal: Int64 = 0
    @Published var history: [Double] = []
    @Published var exitIP = "尚未检测"
    @Published var connectedAt: Date?
    @Published var errorMessage: String?
    @Published var localStorageNotice = ""
    private let preferenceStorage = RecoverableSettings<Preferences>(Paths.root.appendingPathComponent("preferences.json"), validate: SettingsValidation.preferences)
    private let profileStorage = RecoverableSettings<[Profile]>(Paths.root.appendingPathComponent("profiles.json"), validate: SettingsValidation.profiles)
    @Published var working = false
    @Published var importBusy = false
    @Published var testingNodes = false
    @Published var screeningPreparing=false
    @Published var screeningBrowserBusy=false
    @Published var screeningBrowserVisit:ScreeningBrowserVisit?
    @Published var screeningBrowserChecks:[ScreeningBrowserCheck]=[]
    @Published var screeningReturnProfileID:UUID?
    var screeningReturnLine:String?
    @Published var screeningBusy=false
    @Published var screeningProgress=""
    @Published var screeningProfileID:UUID?
    @Published var screeningFailure:String?
    @Published var requestedScreeningProfile:Profile?
    @Published var screeningReport:NodeScreeningReport?
    var screeningTask:Task<Void,Never>?
    @Published var feedbackBusy = false
    @Published var speedBusy = false
    @Published var speedMeasurement:SpeedMeasurement?
    @Published var speedHistory:[SpeedMeasurement]=[]
    @Published var catalogs:[UUID:[SubscriptionLine]]=[:]
    @Published var preparedLines:[UUID:[String]]=[:]
    @Published var catalogErrors:[UUID:String]=[:]
    @Published var lineSwitchBusy=false
    @Published var speedDetail="选择一条已连接线路，分别测试上传和下载。"
    private var speedTask:Task<Void,Never>?
    private var speedAttemptSucceeded=false
    @Published var loginLaunchEnabled = SMAppService.mainApp.status == .enabled
    @Published var systemApplied = false
    @Published var needsRecovery = false
    @Published var engineVersion = "Mihomo"
    @Published var fullProtection = true
    @Published var guardOptions = GuardOptions()
    @Published var guardStatus = GuardStatus() {didSet{coverage.observe(guardStatus);if guardStatus.generation != oldValue.generation || guardStatus.mixedPort != oldValue.mixedPort{cancelSpeedMeasurement(reason:"防护会话改变，测速已取消。")}}}
    @Published var guardBusy = false
    @Published var preactivationProgress=""
    @Published var preactivationAuthorized=false
    @Published var guardStatusReadable=false {didSet{if !guardStatusReadable{coverage.observe(nil,readable:false)}}}
    @Published var preparationBusy=false
    @Published var preparationBusiness:PreparationBusiness?
    @Published var preparationBusinessDetail="尚未读取本机设备授权。"
    @Published var preparationBrowserDetail="尚未读取浏览器策略。"
    @Published var preparationBrowserConfigured=false
    @Published var preparationProfilePresent=false
    @Published var preparationProfileID:UUID?
    @Published var preparationRefreshedAt:Date?
    @Published var timeReference:ClockReference?
    @Published var timezoneSyncDetail="连接后自动同步出口时区。"
    @Published var detectedExitTimezone:String?
    var timezoneSessionKey:String?
    var detectedTimezoneSession:String?
    @Published var timezoneSyncBusy=false
    @Published var timeCheckBusy=false
    @Published var timeCheckDetail="连接完整防护后，可比较两个HTTPS来源的参考时间。"
    @Published var doctorReports=[DoctorReport]()
    @Published var currentReportID:String?
    @Published var deepCheckProgress=""
    private var lastAutomaticDoctor=Date.distantPast
    var preactivationActive: Bool {guardStatus.installed && guardStatus.mode=="preactivation" && guardStatus.phase != "idle"}
    var hasNetworkConflict:Bool {displayNetworkConflicts?.isEmpty == false}
    var conflictBlockConfirmed:Bool {
        guard guardStatusReadable,guardStatus.owner==getuid(),guardStatus.phase=="blocked",
              guardStatus.firewallLoaded,guardStatus.ipv6Blocked,
              let checked=guardStatus.networkConflictCheckedAt else{return false}
        return (-5...10).contains(Date().timeIntervalSince(checked))
    }
    var connectionTitle:String {
        if hasNetworkConflict {return conflictBlockConfirmed ? "网络冲突，公网已阻断" : "网络冲突，阻断未确认"}
        if phase.isConnected,!systemProtectionActive {return "旧版代理连接，未全机防护"}

        if guardStatus.mode=="wifi-login",guardStatus.phase=="paused"{return "认证 Wi-Fi，临时联网"}
        return preactivationActive ? (guardStatus.phase=="preactivation" && guardStatus.firewallLoaded && guardStatus.ipv6Blocked ? "等待开通，公网已阻断" : "开通前阻断需要处理") : phase.title
    }
    var screeningSelectionAllowed:Bool {
        ScreeningInteractionPolicy.canSelect(storageWritable:profileStorage.writable && preferenceStorage.writable,busy:screeningPreparing || screeningBrowserBusy || diagnosticRepairBusy || screeningBusy || importBusy || guardBusy || phase.isBusy,active:hasActiveSession,phase:guardStatus.phase)
    }
    var configurationLocked: Bool {importBusy || screeningBusy || screeningPreparing || screeningBrowserBusy || diagnosticRepairBusy || !profileStorage.writable || (hasActiveSession && !preactivationActive)}
    var configurationLockDetail: String {profileStorage.writable ? "请先停止防护，再修改配置。" : (profileStorage.warning ?? "节点索引尚未安全加载，请检查本地数据后重启。")}
    var systemProtectionActive: Bool {guardStatus.phase != "idle" && guardStatus.installed}
    var systemProtectionConnected: Bool {guardStatus.phase == "protected" || guardStatus.phase == "paused"}
    @Published var localNetworkConflicts:[String]?
    private var localConflictCheckedAt=Date.distantPast
    private var localConflictBusy=false
    var displayNetworkConflicts:[String]? {fullProtection || systemProtectionActive ? guardStatus.networkConflicts : localNetworkConflicts}
    private var engine: Process?
    private var client: APIClient?
    private var pollTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var previousTotals: (Int64, Int64, Date)?
    var generation = UUID()
    private var failures = 0
    private(set) var preparingConnection=false
    private var lastObservedProtectionState:String?

    var selectedProfile: Profile? { profiles.first { $0.id == preferences.selectedProfileID } }
    var trayStatus:TrayStatus {TrayStatus(guardStatus,reachable:guardStatusReadable,busy:guardBusy || phase.isBusy || importBusy || working,owner:getuid())}
    var canRequestConnection: Bool { !screeningPreparing && !screeningBrowserBusy && !diagnosticRepairBusy && !setupBusy && !preparingConnection && preferenceStorage.writable && profileStorage.writable && selectedProfile != nil && !phase.isBusy && !importBusy && !needsRecovery && engine?.isRunning != true && (!systemProtectionActive || preactivationActive) && !guardBusy && !screeningBusy }
    var canConnect:Bool {canRequestConnection && clientActivated}
    var connectionActionTitle:String {clientActivated ? "一键连接固定线路" : "请先激活客户端"}
    var hasActiveSession: Bool { engine?.isRunning == true || systemApplied || needsRecovery || systemProtectionActive }
    var statusDetail: String {
        if hasNetworkConflict {return conflictBlockConfirmed ? "后台已加载阻断规则并清理旧连接。处理冲突后重新检查，再恢复澄路独占连接。" : "检测到其他代理，但尚未确认全机阻断；当前仍可能联网。请处理冲突并开启全机防护。"}

        if systemProtectionActive {return guardStatus.detail}
        switch phase {
        case .connected:
            return systemApplied ? "系统代理已开启。遵循系统代理设置的应用将使用所选线路。" : "本地代理正在运行。需要在应用中设置 127.0.0.1:\(preferences.mixedPort)。"
        case .disconnected: return profiles.isEmpty ? "添加你的订阅或节点，开始建立自己的连接。" : "选择一份配置，连接后可以测试线路和查看流量。"
        case .connecting: return "正在校验配置、启动内核并确认节点。"
        case .disconnecting: return "先还原代理设置，再停止连接内核。"
        case .paused(let date): return "已恢复原代理设置，将于 \(date.formatted(date: .omitted, time: .shortened)) 尝试重新连接。"
        case .failed(let text): return text
        }
    }

    init(startBackgroundTasks:Bool=true) {
        if Bundle.main.object(forInfoDictionaryKey:"ChengluUninstaller") as? Bool == true{return}
        if Bundle.main.object(forInfoDictionaryKey:"ChengluValidation") as? Bool == true {preferences.mixedPort=19890;preferences.controllerPort=19891}
        do {
            try PrivateFiles.directory(Paths.root); try PrivateFiles.directory(Paths.profiles); try PrivateFiles.directory(Paths.runtime)
            if let restored = preferenceStorage.load(defaultValue: preferences) { preferences = restored }
            let existingProviders = try FileManager.default.contentsOfDirectory(at: Paths.profiles, includingPropertiesForKeys: nil).contains { $0.pathExtension == "yaml" }
            if let restored = profileStorage.load(defaultValue: [], allowMissing: !existingProviders, allowDamagedDefault: false) { profiles = restored }
            refreshStorageNotice()
            if let data = try? Data(contentsOf: Paths.root.appendingPathComponent("events.json")) { events = (try? JSONDecoder().decode([EventRecord].self, from: data)) ?? [] }
            needsRecovery = FileManager.default.fileExists(atPath: Paths.proxyMarker.path) || SystemProxy.ours(port: preferences.mixedPort)
            if needsRecovery { phase = .failed("检测到上次系统代理设置，请先恢复网络再连接。") }
        } catch { localStorageNotice = "本地数据目录无法安全读取或创建，已锁定配置修改；请检查权限或磁盘空间后重启。";errorMessage = localStorageNotice }
        if let data=try? Data(contentsOf:Paths.root.appendingPathComponent("protection-options.json")),let value=try? JSONDecoder().decode(GuardOptions.self,from:data){guardOptions=value}
        // All new connections require the privileged exclusive guard. Legacy proxy markers remain recoverable.
        fullProtection=true
        if let data=try? Data(contentsOf:Paths.root.appendingPathComponent("speed-measurement.json")),let saved=try? JSONDecoder().decode(SpeedMeasurement.self,from:data),saved.valid{speedMeasurement=saved}
        if let data=try? Data(contentsOf:Paths.root.appendingPathComponent("speed-history.json")),let saved=try? JSONDecoder().decode([SpeedMeasurement].self,from:data){speedHistory=Array(saved.filter{$0.valid}.suffix(100))}else if let sample=speedMeasurement{speedHistory=[sample]}
        if let data=try? Data(contentsOf:Paths.root.appendingPathComponent("doctor-reports.json")),let reports=try? JSONDecoder().decode([DoctorReport].self,from:data){doctorReports=reports;if let report=reports.first{diagnostics=report.networkItems;currentReportID=report.id}}
        guard startBackgroundTasks else{return}
        Task {await refreshGuardState(attach:true)}
        Task {await refreshPreactivationAccess()}
        Task { if let result = try? await Runner.run(Paths.engine.path, ["-v"]) { engineVersion = result.output.components(separatedBy: .newlines).first ?? "Mihomo" } }
    }

    func save() {
        do {
            try PrivateFiles.write(JSONEncoder().encode(guardOptions),to:Paths.root.appendingPathComponent("protection-options.json"))
            try PrivateFiles.write(Data((fullProtection ? "protected" : "local").utf8),to:Paths.root.appendingPathComponent("connection-mode"))
            if preferenceStorage.writable { try preferenceStorage.save(preferences) }
            if profileStorage.writable { try profileStorage.save(profiles) }
            refreshStorageNotice()
        } catch { refreshStorageNotice();errorMessage = "设置未能全部保存，请检查本地数据提示、权限与磁盘空间。" }
    }
    private func refreshStorageNotice() {
        localStorageNotice = [preferenceStorage.warning, profileStorage.warning].compactMap { $0 }.joined(separator: "\n")
    }
    private func requireProfileStorage() throws {
        defer { refreshStorageNotice() }
        try profileStorage.requireUnchanged()
    }
    func log(_ title: String, _ detail: String = "") {
        events.insert(EventRecord(title: title, detail: detail), at: 0)
        if events.count > 100 { events.removeLast(events.count - 100) }
        if let data = try? JSONEncoder().encode(events) { try? PrivateFiles.write(data, to: Paths.root.appendingPathComponent("events.json")) }
        if preferences.notifications,ProtectionNoticePolicy.titles.contains(title){
            let content=UNMutableNotificationContent();content.title="澄路";content.body=title;content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil))
        }
    }

    func addProfile(name: String, text: String, subscription: Bool,screen:((AppModel,Profile)async->Void)?=nil) async -> Bool {
        guard !configurationLocked && !phase.isBusy else { errorMessage = configurationLockDetail; return false }
        guard profiles.count<5 else{errorMessage="最多保存5个出口。";return false}
        importBusy = true; defer { importBusy = false }
        do {
            let content = subscription ? try await SubscriptionLoader.download(text.trimmingCharacters(in: .whitespacesAndNewlines)) : try ProfileImporter.normalize(Data(text.utf8))
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = Profile(id: UUID(), name: cleanName.isEmpty ? "我的线路" : String(cleanName.prefix(80)), source: subscription ? (URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "订阅") : "本地导入", updatedAt: Date(), isSubscription: subscription,screeningEnabled:true)
            try await validateProvider(content)
            try requireProfileStorage()
            if subscription { try KeychainStore.set(text.trimmingCharacters(in: .whitespacesAndNewlines), for: profile.id) }
            do { try PrivateFiles.write(content, to: Paths.profiles.appendingPathComponent(profile.fileName)) }
            catch { KeychainStore.delete(profile.id); throw error }
            profiles.append(profile); preferences.selectedProfileID = profile.id; save(); log("已添加配置", profile.name)
            nodes = []; exitIP = "尚未检测"
            importBusy=false
            await automaticallyCheckImportedProfile(profile,run:screen)
            return true
        } catch { errorMessage = friendly(error); return false }
    }

    private func validateProvider(_ data: Data) async throws {
        let directory = Paths.runtime.appendingPathComponent("validate-" + UUID().uuidString)
        try PrivateFiles.directory(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try PrivateFiles.write(data, to: directory.appendingPathComponent("provider.yaml"))
        let config = try ConfigFactory.make(providerFile: "provider.yaml", mixedPort: preferences.mixedPort, controllerPort: preferences.controllerPort, secret: UUID().uuidString, allowLAN: preferences.allowLAN, healthCheck: false)
        try PrivateFiles.write(config, to: directory.appendingPathComponent("config.json"))
        let result = try await Runner.run(Paths.engine.path, ["-t", "-d", directory.path, "-f", directory.appendingPathComponent("config.json").path])
        guard result.status == 0 else { throw ChengluError.message("配置未通过内核校验。请确认包含有效的 proxies 节点列表，或重新复制完整节点链接。") }
    }

    func updateProfile(_ profile: Profile) async {
        guard !configurationLocked && !phase.isBusy else { errorMessage = configurationLockDetail; return }
        importBusy = true; defer { importBusy = false }
        do {
            let text = try KeychainStore.get(profile.id)
            let data = try await SubscriptionLoader.download(text); try await validateProvider(data)
            try requireProfileStorage()
            try PrivateFiles.write(data, to: Paths.profiles.appendingPathComponent(profile.fileName))
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index].updatedAt = Date() }
            save(); log("订阅已更新", profile.name)
            importBusy=false
            await automaticallyCheckImportedProfile(profile)
        } catch { errorMessage = friendly(error) }
    }
    func deleteProfile(_ profile: Profile) {
        guard !configurationLocked && !phase.isBusy else { errorMessage = configurationLockDetail; return }
        do { try requireProfileStorage();try FileManager.default.removeItem(at: Paths.profiles.appendingPathComponent(profile.fileName)) }
        catch { errorMessage = "配置文件删除失败，列表已保留。"; return }
        KeychainStore.delete(profile.id); profiles.removeAll { $0.id == profile.id }
        try? FileManager.default.removeItem(at:screeningFile(profile.id));if screeningReport?.profileID==profile.id{screeningReport=nil}
        if preferences.selectedProfileID == profile.id { preferences.selectedProfileID = profiles.first?.id; nodes = [] }
        save(); log("已删除配置", profile.name)
    }

    func connect() async {
        guard !setupBusy && !preparingConnection && !phase.isBusy && !phase.isConnected && !guardBusy else{return}
        preparingConnection=true;defer{preparingConnection=false}
        guard clientActivated else{activationChecked=true;activationDetail="请先输入商家提供的激活码。";return}
        guard preferenceStorage.writable && profileStorage.writable else {errorMessage = localStorageNotice;return}
        do{_ = try await clientPermit();clientActivated=true}catch{activationDetail="本次授权核验未完成："+friendly(error);errorMessage=activationDetail;return}
        fullProtection=true
        guard !needsRecovery else {errorMessage="请先恢复旧版系统代理，再连接全机独占防护。";return}
        guard await reviewConnectionConflicts() else{return}
        await connectProtected()
        preparingConnection=false
        await automaticConnectionChecks()
    }

    func disconnect() async -> Bool {
        if systemProtectionActive {return await stopProtected()}
        guard !phase.isBusy else { return false }
        resumeTask?.cancel(); pollTask?.cancel(); phase = .disconnecting
        do {
            if systemApplied || needsRecovery {
                try await Runner.authorizeProxy("restore")
                try? FileManager.default.removeItem(at: Paths.proxyMarker)
                systemApplied = false; needsRecovery = false
            }
            await stopEngine(); phase = .disconnected; connectedAt = nil; uploadRate = 0; downloadRate = 0
            log("连接已断开", "已还原澄路修改的代理设置。")
            return true
        } catch {
            phase = .failed(friendly(error)); errorMessage = friendly(error)
            // 恢复失败时保留内核，避免主动留下不可用的系统代理。
            if engine?.isRunning == true { startPolling() }
            return false
        }
    }

    func recover() async {
        guard !phase.isBusy else { return }
        working = true; defer { working = false }
        if await disconnect() { log("网络恢复完成", "其他软件后续修改的设置已保留。") }
    }

    func pause(minutes: Int) async {
        if systemProtectionActive {await guardAction("pause",extra:["minutes":minutes]);return}
        guard phase.isConnected, [10,30,60].contains(minutes) else { return }
        guard await disconnect() else { return }
        let until = Date().addingTimeInterval(Double(minutes * 60)); phase = .paused(until)
        log("连接已暂停", "\(minutes) 分钟后尝试恢复；退出软件会取消定时。")
        resumeTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000); self?.resumeTask = nil; await self?.connect() } catch { }
        }
    }

    private func stopEngine() async {
        generation = UUID(); pollTask?.cancel(); client = nil
        if let process = engine, process.isRunning {
            process.terminate()
            for _ in 0..<50 { if !process.isRunning { break }; try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        engine = nil
        try? FileManager.default.removeItem(at: Paths.runtime.appendingPathComponent("config.json"))
        try? FileManager.default.removeItem(at: Paths.runtime.appendingPathComponent("provider.yaml"))
    }

    private func engineEnded(_ token: UUID) {
        guard generation == token else { return }
        pollTask?.cancel(); uploadRate = 0; downloadRate = 0
        if phase == .connecting { return }
        phase = .failed(systemApplied ? "连接内核意外退出，系统代理仍保留。请恢复网络后重新连接。" : "连接内核意外退出，请检查配置后重新连接。")
        log("连接内核已退出", "未自动切换为直接上网。")
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            }
        }
    }
    func refreshLocalConflicts() async {
        guard !systemProtectionActive,!localConflictBusy else{return}
        localConflictBusy=true;defer{localConflictBusy=false;localConflictCheckedAt=Date()}
        let watcher=engine?.isRunning == true ? engine?.processIdentifier : nil
        let session=generation
        do {
            async let ps=Runner.run("/bin/ps",["-axo","pid=,ppid=,comm="],timeout:5)
            async let vpn=Runner.run("/usr/sbin/scutil",["--nc","list"],timeout:5)
            async let v4=Runner.run("/usr/sbin/netstat",["-rn","-f","inet"],timeout:5)
            async let v6=Runner.run("/usr/sbin/netstat",["-rn","-f","inet6"],timeout:5)
            let (p,v,r4,r6)=try await (ps,vpn,v4,v6)
            guard session==generation else{localNetworkConflicts=nil;return}
            guard [p.status,v.status,r4.status,r6.status].allSatisfy({$0==0}) else{localNetworkConflicts=nil;return}
            let identity=LocalEngineOwnership.inspect(p.output,appPID:getpid(),watcherPID:watcher,helperPath:Paths.helper.path,enginePath:Paths.engine.path)
            var reasons=NetworkConflictPolicy.reasons(vpn:v.output,routes:r4.output+"\n"+r6.output,processes:identity.processes,ownPID:getpid(),ownTunnel:nil,addressedTunnels:Self.addressedInterfaces(),ownedPIDs:identity.owned)
            let canOwnProxy = !identity.owned.isEmpty && systemApplied
            if SystemProxy.hasOther(port:canOwnProxy ? preferences.mixedPort : -1){reasons.append("系统存在其他代理或自动代理配置")}
            localNetworkConflicts=Array(Set(reasons)).sorted()
        } catch {localNetworkConflicts=nil}
    }
    private static func addressedInterfaces()->Set<String> {
        var head:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head)==0,let first=head else{return []};defer{freeifaddrs(head)}
        var result=Set<String>();var ptr:UnsafeMutablePointer<ifaddrs>?=first
        while let item=ptr {
            defer{ptr=item.pointee.ifa_next}
            guard let a=item.pointee.ifa_addr,[AF_INET,AF_INET6].contains(Int32(a.pointee.sa_family)) else{continue}
            var host=[CChar](repeating:0,count:Int(NI_MAXHOST))
            guard getnameinfo(a,socklen_t(a.pointee.sa_len),&host,socklen_t(host.count),nil,0,NI_NUMERICHOST)==0 else{continue}
            let address=String(cString:host).lowercased()
            if !address.hasPrefix("fe80:"),!address.hasPrefix("ff"),!address.hasPrefix("169.254."),!address.hasPrefix("127."),address != "::1" {result.insert(String(cString:item.pointee.ifa_name))}
        }
        return result
    }

    private func poll() async {
        if !fullProtection,Date().timeIntervalSince(localConflictCheckedAt)>10 {await refreshLocalConflicts()}
        if systemProtectionActive {
            await refreshGuardState()
            if !working,systemProtectionConnected,Date().timeIntervalSince(lastAutomaticDoctor)>300 {lastAutomaticDoctor=Date();await runSecurityCheck(automatic:true)}
        }
        guard let api = client else { return }
        do {
            let data = try await api.request("/connections")
            let up = (data["uploadTotal"] as? NSNumber)?.int64Value ?? 0
            let down = (data["downloadTotal"] as? NSNumber)?.int64Value ?? 0
            let now = Date()
            if let last = previousTotals {
                let elapsed = max(0.1, now.timeIntervalSince(last.2))
                uploadRate = Double(max(0,up-last.0))/elapsed; downloadRate = Double(max(0,down-last.1))/elapsed
                history.append(downloadRate); if history.count > 30 { history.removeFirst() }
            }
            uploadTotal = up; downloadTotal = down; previousTotals = (up,down,now); failures = 0
            try await refreshNodes()
            if systemApplied && !SystemProxy.fullyApplied(port: preferences.mixedPort) {
                if phase.isConnected { log("系统代理已变化", "可能由网络切换或其他软件修改；请断开后重新连接。") }
                phase = .failed("系统代理已被更改或当前网络未接入代理。请断开后重新连接。")
            }
        } catch { failures += 1; if failures == 3 { phase = .failed("内核连续无响应，请恢复网络后重试。"); log("内核无响应") } }
    }
    func refreshScreeningState()async throws {
        await refreshGuardState()
        guard guardStatusReadable else{throw ChengluError.message("无法读取防护状态，请稍后重试。")}
        guard guardStatus.phase=="protected" else{return}
        let generation=guardStatus.generation
        guard client != nil else{throw ChengluError.message("尚未连接到线路控制器，请稍后重试。")}
        try await refreshNodes()
        await refreshGuardState()
        guard guardStatusReadable,guardStatus.phase=="protected",guardStatus.generation==generation else{throw ChengluError.message("读取期间连接已改变，请重试。")}
    }
    func refreshNodes() async throws {
        guard let api = client else { return }
        let group = try await api.request("/proxies/" + APIClient.segment(ConfigFactory.choice))
        let list:[[String:Any]]
        if systemProtectionActive {
            let provider=try await api.request("/providers/proxies/user")
            list=provider["proxies"] as? [[String:Any]] ?? []
        }else{
            let response=try await api.request("/proxies")
            let all=response["proxies"] as? [String:[String:Any]] ?? [:]
            list=(group["all"] as? [String] ?? []).compactMap{all[$0]}
        }
        nodes = list.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let records = item["history"] as? [[String: Any]] ?? []
            let delay = (records.last?["delay"] as? NSNumber)?.intValue
            return NodeInfo(name: name, type: item["type"] as? String ?? "Proxy", delay: (delay ?? 0) > 0 ? delay : nil, alive: item["alive"] as? Bool ?? true)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        selectedNode = group["now"] as? String ?? ConfigFactory.automatic
        if selectedNode == ConfigFactory.automatic {
            let auto = try await api.request("/proxies/" + APIClient.segment(ConfigFactory.automatic))
            actualNode = auto["now"] as? String ?? ""
        } else { actualNode = selectedNode }
    }
    func selectNode(_ name: String) async {
        guard canSelectLine, !lineSwitchBusy, let api = client, (name==ConfigFactory.automatic && fullProtection && selectedProfile?.managedExitID != nil) || nodes.contains(where:{$0.name==name}) else { return }
        lineSwitchBusy=true;defer{lineSwitchBusy=false}
        cancelSpeedMeasurement(reason:"正在切换线路，测速已取消。")
        do {
            _ = try await api.request("/proxies/" + APIClient.segment(ConfigFactory.choice), method: "PUT", body: ["name": name])
            _ = try? await api.request("/connections", method: "DELETE")
            try await refreshNodes();rememberLine(name);await refreshGuardState(); exitIP = "尚未检测"; log("已切换线路", name)
        } catch {try? await refreshNodes();if selectedNode==name{rememberLine(name)};await refreshGuardState();errorMessage = "线路切换未完成："+friendly(error) }
    }
    func testNodes() async {
        guard phase.isConnected, let api = client, !testingNodes else { return }
        testingNodes = true; defer { testingNodes = false }
        do {
            // 每个节点单独测试，最多顺序运行；不把未测到的显示成 0 ms。
            for node in nodes {
                guard phase.isConnected else { break }
                _ = try? await api.request("/proxies/" + APIClient.segment(node.name) + "/delay", query: [URLQueryItem(name: "url", value: "https://www.gstatic.com/generate_204"), URLQueryItem(name: "timeout", value: "5000")])
            }
            try await refreshNodes(); log("线路延迟测试完成")
        } catch { errorMessage = "延迟测试未完成。" }
    }

    var speedContext:SpeedContext? {
        guard phase.isConnected,let id=selectedProfile?.id,!actualNode.isEmpty else{return nil}
        if systemProtectionActive {
            guard guardStatusReadable,guardStatus.phase=="protected" else{return nil}
            return SpeedContext(profileID:id,node:actualNode,generation:"system:"+guardStatus.generation,port:guardStatus.mixedPort)
        }
        return SpeedContext(profileID:id,node:actualNode,generation:"local:"+generation.uuidString,port:preferences.mixedPort)
    }
    var canSelectLine:Bool {!screeningPreparing && !screeningBrowserBusy && !screeningBusy && !diagnosticRepairBusy && (phase.isConnected || (systemProtectionActive && guardStatus.phase=="blocked" && !preactivationActive && !nodes.isEmpty))}
    private func rememberLine(_ name:String){if let id=selectedProfile?.id,let index=profiles.firstIndex(where:{$0.id==id}){profiles[index].selectedLine=name;save()}}
    func latestSpeed(node:String,direction:SpeedDirection)->SpeedMeasurement?{speedHistory.last{$0.context?.profileID==selectedProfile?.id && $0.node==node && $0.transferDirection==direction}}
    func speedLabel(node:String,direction:SpeedDirection)->String{
        guard let sample=latestSpeed(node:node,direction:direction) else{return direction.title+" 未测速"}
        let prefix=SpeedTestPolicy.current(sample,context:speedContext) ? "" : "历史 "
        return prefix+direction.title+String(format:" %.1f Mbps",sample.megabitsPerSecond)+" · "+sample.measuredAt.formatted(date:.abbreviated,time:.shortened)
    }
    func startSpeedMeasurement(direction:SpeedDirection = .download){
        guard let context=speedContext,!speedBusy else{return}
        speedBusy=true;if direction == .download{speedAttemptSucceeded=false};speedDetail="正在"+direction.title+"测试数据…"
        speedTask=Task{await measureSpeed(context,direction:direction)}
    }
    func cancelSpeedMeasurement(reason:String="测速已取消，未保存本次结果。"){
        guard speedBusy else{return};speedDetail=reason;speedTask?.cancel()
    }
    private func measureSpeed(_ context:SpeedContext,direction:SpeedDirection) async {
        defer{speedBusy=false;speedTask=nil}
        do {
            let output=try await direction == .download ? SpeedDownload.run(port:context.port) : SpeedUpload.run(port:context.port)
            let sample=try SpeedTestPolicy.sample(status:output.status,output:output.output,context:context,direction:direction)
            if systemProtectionActive{await refreshGuardState()}
            try await refreshNodes()
            try Task.checkCancellation()
            guard speedContext==context else{throw ChengluError.message("测速期间线路或连接会话发生变化，本次结果已丢弃。")}
            var history=speedHistory;history.append(sample);history=Array(history.suffix(100))
            try PrivateFiles.write(JSONEncoder().encode(history),to:Paths.root.appendingPathComponent("speed-history.json"));speedHistory=history
            if direction == .download{try PrivateFiles.write(JSONEncoder().encode(sample),to:Paths.root.appendingPathComponent("speed-measurement.json"));speedMeasurement=sample;speedAttemptSucceeded=true}
            speedDetail=direction.title+"测速完成；结果仅代表本次样本。"
            log(direction.title+"测速完成",String(format:"%.1f Mbps，5 MB测试数据。",sample.megabitsPerSecond))
        }catch is CancellationError {if speedDetail.hasPrefix("正在"){speedDetail="测速已取消，未保存本次结果。"}}
        catch{speedDetail=friendly(error);errorMessage=speedDetail}
    }
    private var feedbackURL: URL { Paths.root.appendingPathComponent("line-feedback-history.json") }
    private func savedFeedback() throws -> [LocalLineFeedback] {
        if !FileManager.default.fileExists(atPath:feedbackURL.path){return []}
        return try JSONDecoder().decode([LocalLineFeedback].self,from:Data(contentsOf:feedbackURL))
    }
    func reportPoorLine() async {
        guard phase.isConnected,!testingNodes,!feedbackBusy else{return}
        feedbackBusy=true;defer{feedbackBusy=false}
        let previous=actualNode,profileID=selectedProfile?.id,exitID=selectedProfile?.managedExitID
        let deviceID=try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
        do {
            var saved=try savedFeedback()
            guard saved.filter({$0.ticketID==nil}).count<100 else{throw ChengluError.message("已有100条待处理的本地反馈，请先重试同步。")}
            await testNodes()
            guard selectedProfile?.id==profileID else{throw ChengluError.message("测试期间出口已变化，请在当前出口重新反馈。")}
            let changed=phase.isConnected && actualNode != previous
            saved.append(LocalLineFeedback(sampleCount:nodes.count,switched:changed,exitID:exitID,deviceID:deviceID))
            if saved.count>200{saved.removeAll{$0.ticketID != nil && $0.created<Date().addingTimeInterval(-30*86400)}}
            try PrivateFiles.write(JSONEncoder().encode(saved),to:feedbackURL)
            log("线路反馈已保存",changed ? "已尝试当前出口内的替代线路。" : "未切换到其他出口，问题摘要已保留。")
            await syncLineFeedback()
        }catch{errorMessage=friendly(error)}
    }
    func retryLineFeedback() async {
        guard !feedbackBusy else{return};feedbackBusy=true;defer{feedbackBusy=false}
        await syncLineFeedback()
    }
    private func syncLineFeedback() async {
        do {
            var saved=try savedFeedback()
            guard let raw=try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8),let device=UUID(uuidString:raw) else {
                log("反馈保留在本机","尚未绑定业务设备；可以在业务中心手动创建工单。");return
            }
            let pending=saved.indices.filter{saved[$0].ticketID==nil && saved[$0].deviceID==raw}
            guard !pending.isEmpty else{log("没有待同步反馈","只同步当前绑定设备提交的记录。");return}
            let runtime=BusinessRuntime.shared;await runtime.start()
            guard runtime.ready else{throw ChengluError.message(runtime.detail)}
            let token=try KeychainStore.get(device)
            for i in pending.prefix(5) {
                var body:[String:Any]=["requestId":saved[i].id,"sampleCount":saved[i].sampleCount,"switched":saved[i].switched]
                if let exit=saved[i].exitID{body["exitId"]=exit}
                let data=try await runtime.request("/device/line-feedback",token:token,body:body)
                guard let result=try JSONSerialization.jsonObject(with:data) as? [String:Any],let ticket=result["ticketId"] as? String,UUID(uuidString:ticket) != nil else{throw ChengluError.message("工单创建结果无法确认，反馈仍保留待重试。")}
                saved[i].ticketID=ticket
                try PrivateFiles.write(JSONEncoder().encode(saved),to:feedbackURL)
                log("线路工单已创建",runtime.websiteManaged ? "可在官网客户中心的工单中查看及回复。" : "可在本机业务中心的工单中查看及回复。")
            }
        }catch{log("反馈尚未同步","本地记录已保留；服务或授权恢复后可重试。")}
    }
    func configureBrowser(_ id:String) {
        guard id=="all" || BrowserProtection.browsers.contains(where:{$0.id==id}) else{errorMessage="浏览器策略标识无效。";return}
        do{try browserPolicyGuide.prepareAndOpen();errorMessage=nil}
        catch{errorMessage=browserPolicyGuide.issue}
    }
    func openBrowserPolicySettings(){browserPolicyGuide.settings()}
    func setNotifications(_ enabled:Bool) async {
        if enabled {do{let granted=try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]);preferences.notifications=granted;if !granted{errorMessage="系统未允许通知，可在系统设置中开启。"}}catch{preferences.notifications=false;errorMessage="通知权限申请未完成。"}}
        else{preferences.notifications=false};save();await BusinessNotifications.shared.preferenceChanged(enabled:preferences.notifications)
    }
    func setLoginLaunch(_ enabled:Bool) {
        do{if enabled{try SMAppService.mainApp.register()}else{try SMAppService.mainApp.unregister()};loginLaunchEnabled=SMAppService.mainApp.status == .enabled;if enabled && !loginLaunchEnabled{errorMessage="请在系统设置的登录项中批准澄路。"}}
        catch{loginLaunchEnabled=SMAppService.mainApp.status == .enabled;errorMessage="登录自启设置未完成，请确认应用安装位置及系统登录项权限。"}
    }
    func diagnose() async {
        guard !diagnosticRepairBusy else{return}
        if fullProtection {await runSecurityCheck();return}
        guard !working else { return }; working = true; activeDiagnostic = .basic; defer { working = false; activeDiagnostic=nil }
        var result = [Diagnostic(id:"engine",title:"连接内核",verdict:engine?.isRunning == true ? .pass : .warning,detail:engine?.isRunning == true ? "内核进程正在运行。" : "当前没有运行中的澄路连接。")]
        result.append(Diagnostic(id:"config",title:"线路配置",verdict:selectedProfile == nil ? .warning : .pass,detail:selectedProfile?.name ?? "请先添加订阅或节点。"))
        if phase.isConnected, let api = client {
            let healthy = (try? await api.request("/version")) != nil
            result.append(Diagnostic(id:"api",title:"本机控制接口",verdict:healthy ? .pass : .fail,detail:healthy ? "仅监听本机，随机密钥认证通过。" : "无法连接控制接口。"))
            result.append(Diagnostic(id:"proxy",title:"系统代理",verdict:systemApplied ? (SystemProxy.fullyApplied(port:preferences.mixedPort) ? .pass : .fail) : .warning,detail:systemApplied ? "已核对 HTTP、HTTPS、SOCKS 和自动代理配置。" : "当前仅提供本地代理端口；应用需要手动设置。"))
            do {
                let response = try await Runner.run("/usr/bin/curl", ["--silent","--show-error","--fail","--max-time","12","--noproxy","", "--proxy","http://127.0.0.1:\(preferences.mixedPort)","https://www.cloudflare.com/cdn-cgi/trace"], timeout: 15)
                let ip = response.output.components(separatedBy:.newlines).first(where:{$0.hasPrefix("ip=")}).map{String($0.dropFirst(3))}
                if response.status == 0, let ip, ip.range(of:#"^[0-9a-fA-F:.]+$"#,options:.regularExpression) != nil {
                    exitIP = ip; result.append(Diagnostic(id:"egress",title:"代理出口连通性",verdict:.pass,detail:"经本地代理访问 Cloudflare 成功，出口：\(ip)。"))
                } else { result.append(Diagnostic(id:"egress",title:"代理出口连通性",verdict:.fail,detail:"本次未能通过代理访问检测地址；请测试或更换线路。")) }
            } catch { result.append(Diagnostic(id:"egress",title:"代理出口连通性",verdict:.fail,detail:"出口检测超时，请稍后重试。")) }
        }
        await refreshLocalConflicts()
        let conflicts=localNetworkConflicts
        result.append(Diagnostic(id:"conflicts",title:"其他代理与内核",verdict:conflicts == nil ? .unknown : conflicts!.isEmpty ? .pass : .warning,detail:conflicts == nil ? "未能完成系统冲突检查，请稍后重试。" : conflicts!.isEmpty ? "已检查活动 VPN、隧道路由、内核进程及系统代理；核实属于当前会话的内核和代理不计为冲突。" : conflicts!.joined(separator:"；")))
        result.append(Diagnostic(id:"scope",title:"本次连接覆盖范围",verdict:.info,detail:"当前为系统代理模式，遵循系统代理的浏览器和应用使用固定线路。全机 TUN 与防火墙保护需选择全机防护模式；本次不宣称全机防泄漏。"))
        result.append(Diagnostic(id:"leak",title:"浏览器与绕行实测",verdict:.info,detail:"自动检查将打开默认浏览器并记录 IPv4、IPv6 与 WebRTC；浏览器报告单独保存。系统代理模式无法约束所有 DNS 或 UDP 流量。",execution:.separateTest))
        result=result.map{var row=$0;row.execution=row.execution ?? .measured;return row}
        var report=DoctorReport();report.kind="系统代理连接检查";report.profileID=selectedProfile?.id;report.guardGeneration=generation.uuidString;report.engineVersion=engineVersion;report.items=result;report.completedAt=Date()
        doctorReports.insert(report,at:0);doctorReports=Array(doctorReports.prefix(100));currentReportID=report.id
        do{try PrivateFiles.write(JSONEncoder().encode(doctorReports),to:Paths.root.appendingPathComponent("doctor-reports.json"))}catch{log("检查报告保存失败",friendly(error))}
        diagnostics = result; log("连接诊断完成", "\(result.filter{$0.verdict == .pass}.count) 项通过，未检测项单独列出。")
    }

    func runSecurityCheck(automatic:Bool=false,withinRepair:Bool=false) async {
        guard !diagnosticRepairBusy || withinRepair else{return}
        guard !working else{return};working=true;activeDiagnostic = .basic;defer{working=false;activeDiagnostic=nil}
        var report=DoctorReport();report.kind=automatic ? "后台自动检查" : "常规检查";report.engineVersion=engineVersion;report.profileID=selectedProfile?.id;report.guardGeneration=guardStatus.generation
        var rows=DoctorCatalog.initial()
        func record(_ id:String,_ verdict:Diagnostic.Verdict,_ detail:String,_ evidence:[String]=[],_ limitations:String="") {
            guard let i=rows.firstIndex(where:{$0.id==id}) else{return}
            rows[i].verdict=verdict;rows[i].detail=detail;rows[i].evidence=evidence;rows[i].limitations=limitations;rows[i].measuredAt=Date();rows[i].execution = .measured
        }
        var backendIssue=""
        do{let fresh=try await ProtectionBridge.status();guardStatus=fresh;guardStatusReadable=true;report.guardGeneration=fresh.generation}
        catch{guardStatusReadable=false;backendIssue=error.localizedDescription}
        let connected=guardStatusReadable && guardStatus.phase=="protected"
        let os=ProcessInfo.processInfo.operatingSystemVersion
        record("E1",os.majorVersion>=14 ? .pass : .fail,"macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)，当前构建支持macOS 14及以上。",[ProcessInfo.processInfo.operatingSystemVersionString])
        if connected {
            do {
                let reference=try await readTimeReference();timeReference=reference;timeCheckDetail=clockDescription(reference)
                record("E3",abs(reference.offset)+reference.uncertainty<=5 ? .pass : .warning,timeCheckDetail,reference.sources.map{"HTTPS Date: "+$0},"两个来源交叉参考，误差含请求往返与秒级精度；不等于专业授时认证。")
            }catch{timeReference=nil;timeCheckDetail=error.localizedDescription;record("E3",.unknown,timeCheckDetail,[],"缺少两个有效独立来源，不判正常，也不自动改时钟。")}
        }
        if let fs=try? FileManager.default.attributesOfFileSystem(forPath:Paths.root.path),let free=(fs[.systemFreeSize] as? NSNumber)?.int64Value {record("E8",free>500*1024*1024 ? .pass : .warning,"当前可用磁盘空间：\(ByteCountFormatter.string(fromByteCount:free,countStyle:.file))。",["FileManager.systemFreeSize=\(free)"])}
        if !rows.contains(where:{$0.id=="E8" && $0.execution != nil}){record("E8",.unknown,"未能读取应用数据目录所在磁盘的可用空间，请检查目录访问权限。");if let i=rows.firstIndex(where:{$0.id=="E8"}){rows[i].execution = .blocked}}
        if let status=try? await ProtectionBridge.status(),let checked=status.networkConflictCheckedAt,Date().timeIntervalSince(checked)>=(-5),Date().timeIntervalSince(checked)<=10,let conflicts=status.networkConflicts {
            record("E4",conflicts.isEmpty ? .pass : .fail,conflicts.isEmpty ? "当前未发现活动VPN、其他隧道路由、系统代理或已识别网络客户端进程。" : conflicts.joined(separator:"；"),["系统代理、scutil VPN状态、IPv4/IPv6路由、进程名称"],"非穷尽检测；未知或改名的软件仍需结合系统防火墙与实际泄漏检测。")
        }else{record("E4",.unknown,"网络冲突检查未就绪，Claude登录保持禁止。",[],"需要新版后台服务与新鲜检查结果。")}
        if let ext=try? await Runner.run("/usr/bin/systemextensionsctl",["list"],timeout:5),ext.status==0 {record("E6",.info,"系统扩展清单已读取；实际冲突结论见“其他网络软件”。",["systemextensionsctl读取成功"],"需要结合实际过滤规则与冲突测试。")}
        var facts:[String:Any]?
        do{facts=try await ProtectionBridge.request(["action":"doctor"])}
        catch{backendIssue=error.localizedDescription;for id in ["E2","E5","P1","P2","P3","P4","P6","P8"]{record(id,.unknown,"防护后台未返回本项证据："+backendIssue);if let i=rows.firstIndex(where:{$0.id==id}){rows[i].execution = .blocked}}}
        record("E10",guardStatusReadable ? .pass : .unknown,guardStatusReadable ? "已收到 launchd 防护服务的实时 IPC 响应。" : "后台服务未就绪："+backendIssue,["本次 status 请求"],"仅证明当前服务可响应，不代表所有系统后台权限或网络防护均正常。")
        if !guardStatusReadable,let i=rows.firstIndex(where:{$0.id=="E10"}){rows[i].execution = .blocked}
        if let f=facts {
            record("E2",(f["uid"] as? Int)==0 ? .pass : .fail,"已读取后台实际运行身份。",["euid=\(f["uid"] ?? "unknown")"])
            record("E5",f["pfReadable"] as? Bool==true ? .pass : .unknown,"后台已执行PF状态读取。",["本机特权IPC响应成功"],"PF可读取不等于外发流量已经阻断。")
            record("P2",f["pfEnabled"] as? Bool==true ? .pass : (connected ? .fail : .info),"PF实际状态：\(f["pfEnabled"] as? Bool==true ? "已启用" : "未启用")。",["pfctl -s info"])
            let core=f["coreAlive"] as? Bool==true
            record("P3",core ? .pass : (connected ? .fail : .info),core ? "运行进程路径与本实例内核一致。" : "未确认本实例内核运行。",["PID与proc_pidpath核对"])
            record("P4",f["tunnelPresent"] as? Bool==true && core ? .pass : (connected ? .fail : .info),"本实例TUN接口：\(f["tunnelPresent"] as? Bool==true ? "存在" : "不存在")。",["getifaddrs + 内核身份"],"接口存在本身不证明全部流量已接管。")
            if let index=rows.firstIndex(where:{$0.id=="P1"}) {rows[index]=DiagnosticResolution.ruleEvidence(readable:f["pfReadable"] as? Bool==true,connected:connected,anchor:f["anchorReachable"] as? Bool,ipv6:f["ipv6RulePresent"] as? Bool,failClosed:f["failClosedRulePresent"] as? Bool,ruleSetMatches:f["ruleSetMatches"] as? Bool)}
            record("P6",f["dnsLoopback"] as? Bool==true ? .pass : (connected ? .fail : .info),"系统DNS\(f["dnsLoopback"] as? Bool==true ? "已指向本机防护解析器" : "尚未全部指向本机解析器")。",["SCNetworkService DNS配置读取"],"本机DNS设置不证明解析器位置或不存在旁路。")
            record("P8",guardStatus.phase=="paused" ? .warning : .pass,guardStatus.phase=="paused" ? "正在选择性暂停，普通IPv4可由内核直连；IPv6仍按系统规则阻断。" : "后台未报告选择性暂停。",["后台状态="+guardStatus.phase])
            if guardStatus.mode=="wifi-login" {
                record("P6",.warning,"认证Wi-Fi期间，普通域名可通过当前网络DNS解析；Claude域名仍使用代理解析。",["认证暂停状态"],"当前DNS不具备完整防护模式的保密范围。")
                record("P8",.warning,guardStatus.detail,["截止="+(guardStatus.pauseUntil?.description ?? "未知")],"认证完成请恢复完整防护；网站可见真实IPv4。")
            }
            record("L7",.unknown,"系统IPv6阻断规则\(f["ipv6RulePresent"] as? Bool==true ? "已读回" : "未读回")，还需要有IPv6联网能力的环境与物理接口观察。",[],"不把网络本身没有IPv6当成防护成功。")

        }
        if systemProtectionConnected,let checked=guardStatus.checkedAt,Date().timeIntervalSince(checked)<=90,let ip=guardStatus.exitIPv4,IPv4.isAddress(ip) {
            record("E7",.pass,"最近一次代理出口健康请求成功。",["HTTPS经本机代理访问固定IPv4检测地址"],"仅证明该时刻所选线路可用。")
            record("L1",facts?["expectedExitConfigured"] as? Bool==true ? .pass : .warning,"最近检测出口IPv4：\(ip)。",["后台checkedAt="+(guardStatus.checkedAt?.description ?? "unknown")],facts?["expectedExitConfigured"] as? Bool==true ? "仅出口请求，不代表所有进程流量。" : "未配置预期出口IPv4，不能断言与预期一致。")
        }
        var routeEvidence=[String](),routesMatch=connected && guardStatus.tunnel != nil,routeMismatch=false
        for target in ["1.1.1.1","8.8.8.8","9.9.9.9"] {
            let response=try? await Runner.run("/sbin/route",["-n","get",target],timeout:3)
            let iface=response?.status==0 ? SecurityCheckEvidence.routeInterface(response?.output ?? ""):nil
            routeEvidence.append(target+" → "+(iface ?? "未读到"))
            routesMatch=routesMatch && iface != nil && iface==guardStatus.tunnel
            if connected,let iface,let tunnel=guardStatus.tunnel,iface != tunnel{routeMismatch=true}
        }
        record("P5",routesMatch ? .pass:routeMismatch ? .fail:.unknown,routesMatch ? "三个公网测试地址均由本实例 TUN 路由接管。" : "未确认全部测试地址由本实例接管，请检查连接后复测。",routeEvidence,"这是固定公网地址的路由抽检，不代表所有程序的实际路径；直连绕行由深度检查补测。")

        let browser=BrowserProtection.evidence()
        record("P7",browser.configured ? .pass : .info,browser.detail,["macOS强制偏好读回"],"Edge需重启；浏览器URL例外、账户策略及实际WebRTC行为仍需独立浏览器实测。")
        record("C1",DiagnosticEvidencePolicy.timezone(currentExitTimezone.flatMap{ExitTimezone.matches($0)}),timezoneDetail,["TimeZone.autoupdatingCurrent + 当前出口时区查询"],"连接时自动同步一次；允许手动恢复。IP 地理信息可能不准，时区差异不推定账号风险。")
        if !nodes.isEmpty {let tested=nodes.filter{$0.delay != nil};record("S3",tested.isEmpty ? .unknown : .warning,"\(tested.count)/\(nodes.count)条线路有延迟样本；单次样本不代表长期成功率。",tested.map{"\($0.delay ?? 0)ms"})}
        if let sample=speedMeasurement {let current=speedAttemptSucceeded && SpeedTestPolicy.current(sample,context:speedContext);record("S4",current ? .pass : .unknown,String(format:"上次成功下载测试 %.1f Mbps，%lld字节，%.2f秒。",sample.megabitsPerSecond,sample.bytes,sample.seconds),[sample.measuredAt.description,"线路="+sample.node],current ? "仅当前出口、线路和连接会话15分钟内的历史测量，不代表持续吞吐。" : "本次未测成功、结果过期或归属无法确认，未作为当前线路测速通过。")}
        if !rows.contains(where:{$0.id=="E6" && $0.execution != nil}){record("E6",.unknown,"系统扩展清单读取失败或超时；检查没有跳过，请重试并核对系统权限。");if let i=rows.firstIndex(where:{$0.id=="E6"}){rows[i].execution = .blocked}}
        if let profile=selectedProfile {
            if let source=try? Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName)),let normalized=try? await ProtectionBridge.rawProvider(source),let candidates=try? NodeScreeningPolicy.rawNodes(normalized){
                record("S3",.info,"已解析当前配置，共 \(candidates.count) 条节点。",["本次安全解析配置"],"解析成功不代表节点可连通；请在配置中运行线路检测。")
                for url in [screeningFile(profile.id),Paths.root.appendingPathComponent("node-screening/\(profile.id.uuidString)-diagnosis.json")] {
                    if let data=try? Data(contentsOf:url),let result=try? JSONDecoder().decode(NodeScreeningReport.self,from:data),result.current(source:source,profileID:profile.id){
                        record("S3",.info,"已有 \(result.results.count) 条线路的有效检测记录，其中 \(result.results.filter{$0.ipv4 != nil}.count) 条取得出口地址。",["检测时间："+result.measuredAt.formatted()],"引用24小时内、绑定当前订阅的历史样本；不表示本次重新测量或目标准入通过。");break
                    }
                }
            }else{record("S3",.warning,"当前节点配置无法安全解析，请重新检查配置内容。")}
        }else{for id in ["S3"]{record(id,.warning,"尚未选择线路配置，请先在配置页导入并选择订阅。");if let i=rows.firstIndex(where:{$0.id==id}){rows[i].execution = .blocked}}}
        rows=DoctorExecutionPolicy.finish(rows,connected:connected,backendIssue:backendIssue)
        for index in rows.indices {
            if rows[index].id=="P1",rows[index].verdict == .unknown,rows[index].execution == .measured {rows[index].execution = .inconclusive}
            if rows[index].id=="P5",rows[index].verdict == .unknown,rows[index].execution == .measured {rows[index].execution = .blocked}
            if rows[index].id=="P6",rows[index].verdict == .warning,rows[index].detail.contains("本机防护解析器") {rows[index].execution = .inconclusive}
        }
        report.items=rows;report.completedAt=Date();report=DiagnosticResolution.preservingRecentEvidence(report,history:doctorReports);doctorReports.insert(report,at:0);if doctorReports.count>100{doctorReports.removeLast(doctorReports.count-100)}
        diagnostics=report.networkItems;currentReportID=report.id
        do{try PrivateFiles.write(JSONEncoder().encode(doctorReports),to:Paths.root.appendingPathComponent("doctor-reports.json"))}catch{errorMessage="检查已完成，但检查历史未能写入磁盘。"}
        log(automatic ? "后台安全检查完成" : "安全检查完成","\(report.passed)项通过，\(report.problems)项需关注，\(report.unknown)项未验证，\(report.informational)项信息。")
    }
    func showDoctorReport(_ id:String){if let report=doctorReports.first(where:{$0.id==id}){diagnostics=report.networkItems;currentReportID=id}}

    func deepSecurityCheck(alreadyStarted:Bool=false,withinRepair:Bool=false) async {
        guard !diagnosticRepairBusy || withinRepair else{return}
        guard !working,guardStatus.phase=="protected" else{return}
        working=true;activeDiagnostic = .deep;deepCheckProgress="正在启动一分钟物理接口观察…";defer{working=false;activeDiagnostic=nil;deepCheckProgress=""}
        let startedAt=Date(),profileID=selectedProfile?.id,guardGeneration=guardStatus.generation
        do {
            if !alreadyStarted {try await ProtectionBridge.control("deep-check")}
            var data:[String:Any]?
            for elapsed in 0..<80 {
                let state=try await ProtectionBridge.request(["action":"deep-check-status"])
                if state["state"] as? String=="complete"{data=state;break}
                deepCheckProgress="正在观察物理接口，约\(max(0,60-elapsed))秒后完成…";try await Task.sleep(nanoseconds:1_000_000_000)
            }
            guard let data else{throw ChengluError.message("深度检查尚未结束，可以稍后重试查看。")}
            var report=DoctorReport();report.startedAt=startedAt;report.kind="一分钟深度检查";report.engineVersion=engineVersion
            report.profileID=profileID;report.guardGeneration=data["generation"] as? String ?? guardGeneration
            let unchanged=data["contextUnchanged"] as? Bool==true,started=data["captureStarted"] as? Bool==true,seconds=data["observedSeconds"] as? Double ?? 0,dropped=data["droppedByKernel"] as? Int ?? -1
            let probes=data["probes"] as? [String:[String:Any]] ?? [:]
            report.items.append(Diagnostic(id:"L9",title:"一分钟物理接口观察",verdict:DiagnosticEvidencePolicy.observation(contextUnchanged:unchanged,captureStarted:started,seconds:seconds,dropped:dropped),detail:"观察\(Int(seconds))秒；IPv6头部\(data["ipv6Headers"] ?? 0)条，探针目标IPv4头部\(data["ipv4ProbeHeaders"] ?? 0)条，内核报告丢包\(dropped)条。",group:"深度检查",method:"系统tcpdump，仅汇总物理接口包头计数",limitations:"观察窗口完整只记信息，不作为防泄漏通过；BPF观察点与防火墙顺序有关，看到包头不等于数据已离开设备。未保存报文内容。"))
            for (id,title,keys) in [("L2","物理接口IPv4直连",["directIPv4"]),("L3","物理接口DNS直查",["dnsudp","dnstcp"]),("L7","物理接口IPv6直连",["directIPv6"])] {
                report.items.append(SecurityCheckEvidence.direct(id:id,title:title,keys:keys,probes:probes,unchanged:unchanged,rulesVerified:data["rulesVerified"] as? Bool==true,ipv6Available:data["physicalIPv6Available"] as? Bool))
            }
            report.items=report.items.map{var row=$0;if row.execution==nil{row.execution = row.verdict == .unknown ? .blocked : .measured};return row}
            report.completedAt=Date();publishDiagnosticReport(report);log("深度检查完成","一分钟探针与物理接口计数已保存在本机。")
        }catch{
            errorMessage=friendly(error)
            var report=DoctorReport();report.kind="一分钟深度检查";report.startedAt=startedAt;report.completedAt=Date();report.profileID=profileID;report.guardGeneration=guardGeneration
            report.items=[Diagnostic(id:"L9",title:"深度检查未完成",verdict:.unknown,detail:"本次未完成："+friendly(error)+" 请保持完整防护连接后重试。",group:"深度检查",execution:.blocked)]
            publishDiagnosticReport(report)
        }
    }

    @MainActor func cleanStaleProxy(undo:Bool)async {
        guard !working,!guardBusy else{return};working=true;defer{working=false}
        do{try await ProtectionBridge.ensureInstalled();try await ProtectionBridge.control(undo ? "proxy-undo":"proxy-clean");log(undo ? "已撤销残留代理清理":"残留代理检查完成",undo ? "其他软件后续更改保留。":"如发现失效的本机代理已关闭并备份，2 分钟内可撤销；没有可清理项时保持原设置。");await refreshGuardState()}
        catch{errorMessage=friendly(error)}
    }

    func exportDiagnostics() -> String {
        let body="澄路 \(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "development") 网络体检\n报告：\(currentReportID ?? "未生成")\n时间：\(Date().formatted())\n" + diagnostics.map {"[\($0.verdict.rawValue)] \($0.id) \($0.title)：\($0.detail)\n方法：\($0.method)\n范围限制：\($0.limitations)"}.joined(separator:"\n")
        return DiagnosticRedactor.redact(body)
    }

    private func observeProtectionState(phase:String,mode:String) {
        let title=ProtectionNoticePolicy.title(previous:lastObservedProtectionState,phase:phase,mode:mode)
        lastObservedProtectionState=phase+":"+mode
        if let title,!guardBusy {log(title)}
    }
    func refreshGuardState(attach:Bool=false) async {
        if !fullProtection {await refreshLocalConflicts()}
        guard let current=try? await ProtectionBridge.status() else{
            guardStatusReadable=false
            if systemProtectionActive {observeProtectionState(phase:"unknown",mode:"unknown");phase = .failed("后台暂时无响应，不能确认防护状态。请使用独立恢复工具或等待后台恢复。")}
            return
        }
        applyGuardState(current,attach:attach)
    }
    private func applyGuardState(_ current:GuardStatus,attach:Bool=false) {
        guardStatusReadable=true
        observeProtectionState(phase:current.phase,mode:current.mode)
        let previouslyActive=systemProtectionActive
        guardStatus=current
        if current.phase=="idle",previouslyActive {client=nil;phase = .disconnected;uploadRate=0;downloadRate=0;pollTask?.cancel()}
        if current.phase != "idle" {
            fullProtection=true
            client=preactivationActive ? nil : APIClient(guardService:true)
            switch current.phase {
            case "preactivation": phase = .disconnected
            case "protected": phase = .connected
            case "paused": phase = .paused(current.pauseUntil ?? Date())
            case "starting","transitioning","recovering": phase = .connecting
            case "restoring": phase = .disconnecting
            default: phase = .failed(current.detail)
            }
            if let ip=current.exitIPv4{exitIP=ip}else if current.mode=="wifi-login"{exitIP=""}
            if attach {startPolling()}
        }
    }
    private func connectProtected() async {
        guard clientActivated else{activationChecked=true;activationDetail="请输入激活码后再连接。";return}
        guard preferenceStorage.writable && profileStorage.writable else {errorMessage=localStorageNotice;return}
        guard !phase.isBusy,!importBusy,!screeningBusy,!guardBusy,engine?.isRunning != true,let profile=selectedProfile else{return}
        guard !needsRecovery else{errorMessage="请先恢复上一版的系统代理，再开启系统防护。";return}
        guardBusy=true;phase = .connecting;defer{guardBusy=false}
        do {
            try requireProfileStorage()
            try preferenceStorage.requireUnchanged()
            if !systemProtectionActive{try chooseConnectionPorts()}
            let (content,screenedIP)=try await connectionProvider(profile)
            let provider=try await ProtectionBridge.canonicalProvider(content)
            guardOptions.reputationExpiresAt=nil
            if let ip=screenedIP,let report=try? JSONDecoder().decode(NodeScreeningReport.self,from:Data(contentsOf:screeningFile(profile.id))),let receipt=reputationReceipt(report,ip:ip){guardOptions.reputationExpiresAt=Date(timeIntervalSince1970:receipt.expiresAt/1000)}
            if let screenedIP{guardOptions.expectedExitIPv4=screenedIP}
            let admitted=try NodePolicy.sanitize(provider).compactMap{($0["name"] as? String).map{"节点 / "+$0}}
            guardOptions.selectedLine=try LinePolicy.selection(profile.selectedLine,names:admitted)
            if let selected=guardOptions.selectedLine{rememberLine(selected)}
            guardOptions.allowLAN=preferences.allowLAN;guardOptions.mixedPort=preferences.mixedPort;guardOptions.controllerPort=preferences.controllerPort;guardOptions.label=profile.name
            try guardOptions.validate();save()
            guard preferenceStorage.writable && profileStorage.writable else {throw ChengluError.message(localStorageNotice)}
            let action=systemProtectionActive && !preactivationActive ? "switch" : "start"
            var extra=[String:Any]()
            if profile.managedExitID==nil {
                let permit=try await clientPermit()
                extra["subscriptionPermit"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(permit))
            }
            if let ip=screenedIP,let report=try? JSONDecoder().decode(NodeScreeningReport.self,from:Data(contentsOf:screeningFile(profile.id))),let receipt=report.reputation?[ip] {
                let deviceID=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
                guard let device=UUID(uuidString:deviceID) else{throw ChengluError.message("设备绑定无效。")}
                let binding=BusinessBinding(deviceID:deviceID,deviceToken:try KeychainStore.get(device),publicKeyPEM:try BusinessRuntime.shared.publicKey(),exitID:profile.managedExitID ?? "self",revision:0)
                extra["reputation"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(ReputationBinding(business:binding,report:report,receipt:receipt)))
            }
            if let exitID=profile.managedExitID {
                let deviceID=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
                guard let device=UUID(uuidString:deviceID) else{throw ChengluError.message("后台出口缺少本机设备绑定。")}
                let token=try KeychainStore.get(device),key=try BusinessRuntime.shared.publicKey()
                let revision=businessConfigRevision(deviceID:deviceID)
                var binding=BusinessBinding(deviceID:deviceID,deviceToken:token,publicKeyPEM:key,exitID:exitID,revision:revision)
                if BusinessRuntime.shared.websiteManaged {
                    let authority=try WebsiteAuthority.read(BusinessRuntime.shared.folder)
                    if authority.localTest != true{binding.websiteOrigin=authority.origin}
                }
                binding.approvedNodeDigests=try NodePolicy.sanitize(provider).map{try NodeScreeningPolicy.identity($0)}
                binding.screenedIPv4=screenedIP
                extra["business"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(binding))
            }
            extra["connectionFollowup"]=true
            extra["automaticDeepCheck"]=preferences.automaticChecks ?? true
            automaticDeepCheckStarted=false
            let followup=try await ProtectionBridge.control(action,provider:provider,options:guardOptions,extra:extra,prepare:true)
            await refreshGuardState(attach:true);try await refreshNodes();rememberLine(selectedNode)
            timezoneSessionKey=timezoneConnectionKey
            if let zone=followup["timezone"] as? String {
                detectedExitTimezone=zone;detectedTimezoneSession=timezoneConnectionKey
                timezoneSyncDetail="已同步为"+ExitTimezone.displayName(zone)+"；可手动修改或恢复。"
            }else{timezoneSyncDetail=followup["timezoneIssue"] as? String ?? "本次自动时区同步未确认，可在时间设置中重试。"}
            automaticDeepCheckStarted=followup["deepCheckStarted"] as? Bool==true
            if let issue=followup["deepCheckIssue"] as? String {log("自动深度检查未启动",issue)}
            log("系统防护已启动","IPv4出口、系统IPv6阻断与TUN/DNS接管。")
        } catch {refreshStorageNotice();await refreshGuardState(attach:true);if !systemProtectionActive{phase = .failed(friendly(error))};errorMessage=friendly(error)}
    }
    func switchProtectedProfile(_ profile:Profile) async {
        guard !guardBusy,!phase.isBusy else{return}
        if !systemProtectionActive || preactivationActive {preferences.selectedProfileID=profile.id;save();return}
        let old=preferences.selectedProfileID
        preferences.selectedProfileID=profile.id;await connectProtected()
        if guardStatus.label != profile.name {preferences.selectedProfileID=old}
        save()
    }
    private func readTimeReference()async throws->ClockReference {
        let response=try await ProtectionBridge.request(["action":"time-check"])
        return try JSONDecoder().decode(ClockReference.self,from:JSONSerialization.data(withJSONObject:response))
    }
    private func clockDescription(_ reference:ClockReference)->String {
        String(format:"电脑时间比HTTPS参考时间%@ %.1f 秒，测量误差约 ±%.1f 秒。",reference.offset>=0 ? "慢" : "快",abs(reference.offset),reference.uncertainty)
    }
    func checkSystemTime()async {
        guard !timeCheckBusy,!guardBusy,!working else{return};timeCheckBusy=true;defer{timeCheckBusy=false}
        do{let reference=try await readTimeReference();timeReference=reference;timeCheckDetail=clockDescription(reference)}
        catch{timeReference=nil;timeCheckDetail=error.localizedDescription}
    }
    func calibrateSystemTime()async {
        guard !timeCheckBusy,!guardBusy,!working else{return}
        errorMessage=nil;await guardAction("time-sync")
        if errorMessage==nil {
            timeReference=nil
            if let result=guardStatus.clockCalibration {timeCheckDetail=String(format:"系统时间已校准并读回，读回差值 %.2f 秒；参考测量误差约 ±%.1f 秒。",result.residual,result.uncertainty)}
            else{timeCheckDetail="校准请求已返回，但没有读回凭据，请重新检查。"}
        }
    }
    func guardAction(_ action:String,extra:[String:Any]=[:]) async {
        guard !guardBusy else{return};guardBusy=true;defer{guardBusy=false}
        if ["pause","wifi-login","block","preactivate","switch"].contains(action){coverage.interrupt(reason:"paused")}
        cancelSpeedMeasurement(reason:"防护操作开始，测速已取消。")
        do {if ["timezone","preactivate"].contains(action){try await ProtectionBridge.ensureInstalled()};try await ProtectionBridge.control(action,extra:extra);await refreshGuardState(attach:true);log("系统防护状态已更新",action)}
        catch{await refreshGuardState(attach:true);errorMessage=friendly(error)}
    }
    func refreshPreactivationAccess()async {
        let access=try? await ProtectionBridge.request(["action":"preactivation-access"])
        preactivationAuthorized=access?["trusted"] as? Bool==true
    }
    func preparePreactivation()async {
        guard !guardBusy,!hasActiveSession,!working,!importBusy,!screeningBusy else{return}
        guardBusy=true;defer{guardBusy=false}
        preactivationProgress="正在安装并授权本版本的开关；当前网络保持不变…"
        do {
            try await ProtectionBridge.install()
            await refreshPreactivationAccess()
            guard preactivationAuthorized else{throw ChengluError.message("后台尚未确认本版本的开关授权，请重试。")}
            preactivationProgress="本版本已授权，日常开关无需重复输入密码。"
        }catch{preactivationProgress="安装未完成："+friendly(error);errorMessage=friendly(error)}
    }
    func setPreactivation(_ enabled:Bool) async {
        guard !guardBusy,!working,!importBusy,!screeningBusy,!phase.isBusy else{return}
        if enabled && hasActiveSession && !preactivationActive {errorMessage="请先停止当前连接，再开启开通前阻断。";return}
        guard enabled || preactivationActive else{return}
        guardBusy=true;defer{guardBusy=false}
        let started=ProcessInfo.processInfo.systemUptime
        preactivationProgress=enabled ? "正在开启公网阻断…" : "正在关闭阻断并恢复网络…"
        coverage.interrupt(reason:enabled ? "paused":"disconnected")
        cancelSpeedMeasurement(reason:"防护开关正在切换，测速已取消。")
        do {
            let current=try await ProtectionBridge.setPreactivation(enabled){self.preactivationProgress=$0}
            if enabled {preactivationAuthorized=true}
            applyGuardState(current,attach:enabled)
            phase = .disconnected
            let duration=ProcessInfo.processInfo.systemUptime-started
            preactivationProgress=String(format:enabled ? "公网阻断已生效 · %.2f 秒" : "阻断已关闭，网络已恢复 · %.2f 秒",duration)
            log(enabled ? "开通前阻断已启用":"开通前阻断已关闭",preactivationProgress)
        }catch {
            await refreshGuardState(attach:true)
            preactivationProgress="操作未完成："+friendly(error)
            errorMessage=friendly(error)
        }
    }
    private func stopProtected() async -> Bool {
        guard !guardBusy else{return false};guardBusy=true;phase = .disconnecting;defer{guardBusy=false}
        coverage.interrupt(reason:"disconnected")
        do {try await ProtectionBridge.control("stop");guardStatus=try await ProtectionBridge.status();pollTask?.cancel();client=nil;phase = .disconnected;uploadRate=0;downloadRate=0;log("系统防护已停止","已恢复DNS和本实例防火墙规则。");return true}
        catch{await refreshGuardState(attach:true);errorMessage=friendly(error);return false}
    }
    func emergencyRecover() async {
        guard !guardBusy else{return};guardBusy=true;working=true;defer{guardBusy=false;working=false}
        coverage.interrupt(reason:"disconnected")
        cancelSpeedMeasurement(reason:"正在恢复网络，测速已取消。")
        do {
            try await ProtectionBridge.authorize(["rescue-guard",String(getuid())])
            try await Runner.authorizeProxy("restore")
            try? FileManager.default.removeItem(at:Paths.proxyMarker)
            needsRecovery=false;systemApplied=false;await stopEngine();guardStatus=GuardStatus();phase = .disconnected
            log("网络恢复完成","已撤回澄路的DNS、防护规则和代理设置。")
        }catch{errorMessage=friendly(error)}
    }
    func uninstallGuard() async {
        guard !hasActiveSession,!guardBusy,!working else{errorMessage="请先停止连接，再卸载网络防护后台。";return}
        guardBusy=true;defer{guardBusy=false}
        do{try await ProtectionBridge.authorize(["uninstall-guard",String(getuid())]);guardStatus=GuardStatus();log("网络防护后台已卸载","本机配置、账户和检查记录保留。")}
        catch{errorMessage=friendly(error)}
    }
    func stopAndQuit() async {
        guard !guardBusy,!working,!phase.isBusy else{return}
        coverage.interrupt(reason:"user-stopped");await coverage.tick()
        cancelSpeedMeasurement(reason:"正在退出，测速已取消。")
        if systemProtectionActive || guardStatus.installed {
            guardBusy=true
            do {try await ProtectionBridge.control("stop");guardStatus=try await ProtectionBridge.status();client=nil;phase = .disconnected;pollTask?.cancel()}
            catch{guardBusy=false;errorMessage=friendly(error);await refreshGuardState(attach:true);return}
            guardBusy=false
        }else if !(await disconnect()){return}
        guard await BusinessRuntime.shared.stop() else{errorMessage=BusinessRuntime.shared.detail;return}
        AppDelegate.quitExitAuthorized=true;NSApp.terminate(nil)
    }


    private func bindingStatus()async throws->GuardStatus {
        if guardStatus.installed || systemProtectionActive || FileManager.default.fileExists(atPath:GuardIPC.path){return try await ProtectionBridge.status()}
        return GuardStatus()
    }
    private func businessConfigRevision(deviceID:String)->Int {
        let counter=(try? String(contentsOf:Paths.root.appendingPathComponent("business-config-revision"),encoding:.utf8)).flatMap(Int.init) ?? 0
        let cached=try? Data(contentsOf:Paths.root.appendingPathComponent("business-config-envelope.json"))
        return BusinessRevisionScope.floor(deviceID:deviceID,cachedEnvelope:cached,counter:counter)
    }
    func activateWebsiteDevice(_ value:[String:Any]) async -> String? {
        guard businessSyncAllowed else{return "请先进入开通前阻断、手动阻断或停止连接，再绑定设备。"}
        let runtime=BusinessRuntime.shared
        guard runtime.websiteManaged,let code=value["code"] as? String else{return "请从官网授权入口输入激活码。"}
        let pending=Paths.root.appendingPathComponent("pending-website-activation.json")
        working=true
        let credentials:WebsiteActivationCredentials
        do {
            let authority=try WebsiteAuthority.read(runtime.folder),installation=try MachineIdentity.installation()
            let old=(try? Data(contentsOf:pending)).flatMap{try? JSONDecoder().decode(WebsiteActivationRetry.self,from:$0)}
            let retry:WebsiteActivationRetry
            if let old,old.matches(code:code,installation:installation,origin:authority.origin,key:authority.publicKeyPEM){retry=old}
            else{retry=WebsiteActivationRetry(codeHash:WebsiteActivationIntent.digest(code),installation:installation,origin:authority.origin,keyHash:WebsiteActivationIntent.digest(authority.publicKeyPEM),requestKey:UUID().uuidString.lowercased(),createdAt:Date())}
            let intent=WebsiteActivationIntent(origin:authority.origin,publicKeyPEM:authority.publicKeyPEM,code:code,installation:installation,requestKey:retry.requestKey)
            // HTTP loopback authorities are integration-only and must never gain
            // a privileged public-network exception.
            try intent.validate(allowLoopback:authority.localTest==true)
            try PrivateFiles.write(JSONEncoder().encode(retry),to:pending)
            let status=try await bindingStatus()
            guard DeviceBindingPolicy.permits(status,uid:getuid()) else{throw ChengluError.message("防护状态已变化，请进入阻断状态后重试激活。")}
            if status.phase != "idle" {
                guard authority.localTest != true else{throw ChengluError.message("隔离官网只用于本机联调；阻断态激活需要正式 HTTPS 官网。")}
                credentials=try await ProtectionBridge.activateWebsite(intent)
            }else{
                credentials=try await WebsiteActivationHTTP.activate(intent,allowLoopback:authority.localTest==true)
            }
        }catch{working=false;return friendly(error)}
        working=false
        let error=await acceptBusinessActivation(["deviceId":credentials.deviceId,"deviceToken":credentials.deviceToken])
        // Keep the non-secret retry identity for its five-minute window so a
        // lost WebView acknowledgement can repeat without issuing a new token.
        return error
    }

    func acceptBusinessActivation(_ value:[String:Any]) async -> String? {
        guard businessSyncAllowed else{return "请先进入开通前阻断、手动阻断或停止连接，再重试保存设备绑定。"}
        guard let device=value["deviceId"] as? String,let uuid=UUID(uuidString:device),let token=value["deviceToken"] as? String,token.count>=32,token.count<=200 else{return "设备绑定结果无效。"}
        working=true
        do {
            let status=try await bindingStatus()
            guard DeviceBindingPolicy.permits(status,uid:getuid()) else{throw ChengluError.message("绑定期间防护状态已变化，请进入阻断状态后重试。")}
            try await Task.detached(priority:.userInitiated){try KeychainStore.set(token,for:uuid)}.value
            try PrivateFiles.write(Data(device.utf8),to:Paths.root.appendingPathComponent("business-device-id"))
            log("设备已绑定","设备凭据已写入钥匙串。")
            working=false
            return nil
        }catch{working=false;errorMessage=friendly(error);return errorMessage}
    }
    var businessSyncAllowed:Bool {
        ScreeningInteractionPolicy.canSelect(storageWritable:preferenceStorage.writable && profileStorage.writable,busy:working || importBusy || guardBusy || screeningBusy || phase.isBusy,active:systemProtectionActive,phase:guardStatus.phase)
    }
    func syncBusinessConfiguration() async {
        guard businessSyncAllowed else{errorMessage=configurationLockDetail;return}
        working=true;importBusy=true;defer{working=false;importBusy=false}
        do {
            let device=try ScreeningBinding.deviceID(at:Paths.root.appendingPathComponent("business-device-id"))
            let rawID=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
            let token=try KeychainStore.get(device),runtime=BusinessRuntime.shared
            let revisionURL=Paths.root.appendingPathComponent("business-config-revision")
            let floor=businessConfigRevision(deviceID:rawID)
            let envelope:SignedEnvelope
            if runtime.websiteManaged,systemProtectionActive,["preactivation","blocked"].contains(guardStatus.phase) {
                envelope=try await ProtectionBridge.websiteConfiguration(authority:WebsiteAuthority.read(runtime.folder),deviceID:rawID,token:token,revision:floor)
            }else{envelope=try JSONDecoder().decode(SignedEnvelope.self,from:await runtime.request("/device/config",token:token))}
            let verified=try ManagedConfig.verify(envelope,publicKeyPEM:runtime.publicKey(),deviceID:rawID,minimumRevision:floor)
            try requireProfileStorage()
            var next=profiles.filter{$0.managedExitID==nil}
            guard next.count+verified.exits.count<=5 else{throw ChengluError.message("本机与后台出口合计超过5个，请先删除不再使用的出口。")}
            for exit in verified.exits {
                guard let provider=verified.providers[exit.id] else{continue}
                try await validateProvider(provider)
                let old=profiles.first{$0.managedExitID==exit.id}
                var profile=Profile(id:old?.id ?? UUID(),name:exit.name,source:exit.testOnly ? "本机测试后台 · 已验签" : "后台出口 · 已验签",updatedAt:Date(),isSubscription:false);profile.managedExitID=exit.id;profile.selectedLine=old?.selectedLine
                try PrivateFiles.write(provider,to:Paths.profiles.appendingPathComponent(profile.fileName));next.append(profile)
            }
            try PrivateFiles.write(JSONEncoder().encode(envelope),to:Paths.root.appendingPathComponent("business-config-envelope.json"))
            try PrivateFiles.write(Data(String(verified.revision).utf8),to:revisionURL)
            for old in profiles where old.managedExitID != nil && !next.contains(where:{$0.id==old.id}) {try? FileManager.default.removeItem(at:Paths.profiles.appendingPathComponent(old.fileName))}
            profiles=next;if !profiles.contains(where:{$0.id==preferences.selectedProfileID}){preferences.selectedProfileID=profiles.first?.id};save()
            log("后台出口同步完成","配置版本\(verified.revision)，已验证设备、签名及有效期。")
        }catch{errorMessage=friendly(error)}
    }

    func clearHistory() { events = []; try? FileManager.default.removeItem(at: Paths.root.appendingPathComponent("events.json")) }
    func friendly(_ error: Error) -> String {
        if let known = error as? ChengluError { return known.localizedDescription }
        if let known = error as? SavedCredentialAccessError {return known.localizedDescription}
        if let known = error as? CredentialReadWait {return known.localizedDescription}
        if error is DecodingError {return "后台响应格式与客户端不兼容，请重启对应版本的后台后重试。"}
        let ns=error as NSError
        if ns.domain==NSCocoaErrorDomain {
            if ns.code==NSFileReadNoSuchFileError || ns.code==NSFileNoSuchFileError{return "所需配置或授权文件不存在，请重新激活或导入对应配置。"}
            if ns.code==NSFileReadNoPermissionError || ns.code==NSFileWriteNoPermissionError{return "应用无法读写所需文件，请检查本机数据目录权限。"}
            if ns.code==NSFileWriteOutOfSpaceError{return "磁盘空间不足，未保存本次修改。"}
        }
        if ns.domain==NSURLErrorDomain {return "网络请求未完成（错误码 \(ns.code)），请检查当前网络后重试。"}
        return "操作未完成（\((error as NSError).domain) / \((error as NSError).code)），请保留错误编号以便排查。"
    }
}
