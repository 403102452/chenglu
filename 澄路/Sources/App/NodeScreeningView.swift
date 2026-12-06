import SwiftUI

extension AppModel {
    func screeningFile(_ id:UUID)->URL{Paths.root.appendingPathComponent("node-screening/\(id.uuidString).json")}
    func storedScreening(_ profile:Profile)->NodeScreeningReport? {
        let source=try? Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName))
        let reports=[screeningFile(profile.id),Paths.root.appendingPathComponent("node-screening/\(profile.id.uuidString)-diagnosis.json")].compactMap{url in
            (try? Data(contentsOf:url)).flatMap{try? JSONDecoder().decode(NodeScreeningReport.self,from:$0)}
        }.filter{ScreeningTarget.supported.contains($0.target) && $0.profileID==profile.id}
        return reports.sorted { lhs,rhs in
            let left=source.map{lhs.current(source:$0,profileID:profile.id)} ?? false
            let right=source.map{rhs.current(source:$0,profileID:profile.id)} ?? false
            return left == right ? lhs.measuredAt>rhs.measuredAt : left
        }.first
    }
    func loadScreening(_ profile:Profile) {
        guard !screeningBusy else{return}
        screeningReport=storedScreening(profile)
        screeningBrowserChecks=(try? Data(contentsOf:screeningBrowserFile(profile.id))).flatMap{try? JSONDecoder().decode([ScreeningBrowserCheck].self,from:$0)} ?? []
        screeningBrowserVisit=nil
        if screeningProfileID != profile.id{screeningProgress="";screeningFailure=nil}
        screeningProfileID=profile.id
    }
    func profileScreeningSummary(_ profile: Profile) -> (badge: String, detail: String, tone: Tone, ready: Bool) {
        if screeningBusy && screeningProfileID==profile.id{return ("自动体检中",screeningProgress,.neutral,false)}
        if profile.managedExitID != nil && BusinessRuntime.shared.websiteManaged {
            return ("官网托管出口", "服务端签名下发，无需手动筛选", .accent, true)
        }
        guard let source=try? Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName)),let report=storedScreening(profile) else {
            return ("尚无体检结果",screeningProfileID==profile.id ? (screeningFailure ?? "导入后自动检测；可打开体检查看进度或重试") : "新导入或更新订阅后自动体检；已有配置可点击体检补测",.neutral,true)
        }
        let passed=report.results.filter{$0.lineVerdict == .passed}.count
        let fresh=report.current(source:source,profileID:profile.id)
        if passed>0 {
            return (fresh ? "线路体检通过" : "上次体检通过", "\(passed)/\(report.results.count) 条线路可用"+(fresh ? " · 网站验证和 IP 信誉单独展示" : " · 结果已过期或订阅已变化，需复测确认当前状态"),fresh ? .accent : .neutral,true)
        }
        return (fresh ? "体检需处理" : "历史体检结果", "没有取得可用线路结果；打开体检查看原因和处理方法",.caution,true)
    }
    var screeningBindingMissing:Bool {
        (try? ScreeningBinding.deviceID(at:Paths.root.appendingPathComponent("business-device-id"))) == nil
    }
    private func screeningDeviceToken(_ device:UUID)throws->String {
        do{return try KeychainStore.get(device,allowInteraction:false)}
        catch{throw ChengluError.message("客户端授权凭据不可读取，请重新输入激活码；无需重新导入订阅。")}
    }
    func scanProfile(_ profile:Profile,target:ScreeningTarget,diagnosticOnly:Bool=false) {
        guard ScreeningTarget.supported.contains(target) else{screeningFailure="请选择 Claude 或 ChatGPT。";return}
        guard !screeningPreparing,!screeningBrowserBusy,!diagnosticRepairBusy,!screeningBusy,!importBusy,!phase.isBusy,!phase.isConnected,(!systemProtectionActive || preactivationActive || guardStatus.phase=="blocked"),!guardBusy else{screeningFailure="请先进入开通前阻断或手动阻断，再检测节点。系统防护将保持开启。";return}
        screeningProfileID=profile.id;screeningFailure=nil
        if !diagnosticOnly && screeningBindingMissing {
            screeningProgress=""
            screeningFailure=ScreeningBinding.guidance
            return
        }
        importBusy=true;screeningBusy=true;screeningProgress="正在准备独立检测…"
        screeningTask=Task { [weak self] in
            guard let self else{return}
            defer{self.importBusy=false;self.screeningBusy=false;self.screeningTask=nil}
            do {
                let file=Paths.profiles.appendingPathComponent(profile.fileName),source=try Data(contentsOf:file)
                let nodes=try NodeScreeningPolicy.rawNodes(await ProtectionBridge.rawProvider(source))
                var management:ScreeningManagement?
                if diagnosticOnly {
                    self.screeningProgress="正在自动检测线路连通性和出口一致性…"
                }else if BusinessRuntime.shared.websiteManaged {
                    let authority=try WebsiteAuthority.read(BusinessRuntime.shared.folder)
                    // Local HTTP authorities are test environments, never root network exceptions.
                    if authority.localTest != true {
                        let device=try ScreeningBinding.deviceID(at:Paths.root.appendingPathComponent("business-device-id"))
                        management=ScreeningManagement(origin:authority.origin,publicKeyPEM:authority.publicKeyPEM,deviceID:device.uuidString,deviceToken:try screeningDeviceToken(device))
                        try management?.validate()
                    }
                }else{
                    await BusinessRuntime.shared.start()
                    guard BusinessRuntime.shared.ready else{throw ChengluError.message(BusinessRuntime.shared.detail)}
                    let health=try JSONSerialization.jsonObject(with:await BusinessRuntime.shared.request("/health")) as? [String:Any]
                    guard health?["screeningChannel"] as? String=="encrypted-v1" else{throw ChengluError.message("本机业务后台需要更新。请到业务中心点击“重启后台”后重新检测，阻断防护可保持开启。")}
                    let device=try ScreeningBinding.deviceID(at:Paths.root.appendingPathComponent("business-device-id"))
                    management=ScreeningManagement(origin:LocalScreeningChannel.origin,publicKeyPEM:try BusinessRuntime.shared.publicKey(),deviceID:device.uuidString,deviceToken:try screeningDeviceToken(device),localSandbox:true)
                    try management?.validate()
                }
                var report:NodeScreeningReport
                if self.systemProtectionActive {
                    try await ProtectionBridge.ensureInstalled()
                    let session=try ProtectedScreeningSession(id:UUID().uuidString,profileID:profile.id.uuidString,sourceDigest:NodeScreeningPolicy.digest(source),target:target)
                    do {
                        var extra:[String:Any]=["target":target.rawValue,"jobID":session.id.uuidString,"profileID":profile.id.uuidString,"sourceDigest":session.sourceDigest]
                        if let management{extra["management"]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(management))}
                        try await ProtectionBridge.control("screening-start",provider:JSONSerialization.data(withJSONObject:["proxies":nodes]),extra:extra)
                        await self.refreshGuardState()
                        while true {
                            try Task.checkCancellation()
                            let value=try await ProtectionBridge.request(["action":"screening-status","jobID":session.id.uuidString])
                            if value["running"] as? Bool != true {
                                _ = try session.validate(value)
                                guard let raw=value["report"] else{throw ChengluError.message(value["error"] as? String ?? "探测未完成。")}
                                report=try JSONDecoder().decode(NodeScreeningReport.self,from:JSONSerialization.data(withJSONObject:raw));break
                            }
                            self.screeningProgress="保护态并发探测中；普通应用仍保持阻断。"
                            try await Task.sleep(nanoseconds:1_000_000_000)
                        }
                    }catch{_ = try? await ProtectionBridge.request(["action":"screening-cancel","jobID":session.id.uuidString]);throw error}
                }else{
                    report=try await NodeScreeningRunner.run(nodes:nodes,source:source,profileID:profile.id,target:target,engine:Paths.engine,helper:Paths.helper,root:Paths.runtime,management:management){done,total in self.screeningProgress="正在检测 \(done)/\(total) 条线路；可随时取消"}
                }
                if report.reputation==nil{report.reputation=[:]}
                if !diagnosticOnly,management==nil,let rawID=try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8),let device=UUID(uuidString:rawID),let token=try? KeychainStore.get(device,allowInteraction:false) {
                    await BusinessRuntime.shared.start()
                    guard BusinessRuntime.shared.ready else{throw ChengluError.message(BusinessRuntime.shared.detail)}
                    for ip in Set(report.results.filter(\.transportAvailable).compactMap(\.ipv4)).sorted() {
                        try Task.checkCancellation();self.screeningProgress="正在查询 \(ip) 的 IP 信誉…"
                        if let raw=try? await BusinessRuntime.shared.request("/device/screening-reputation",token:token,body:["ip":ip,"sourceDigest":report.sourceDigest,"reportId":report.id.uuidString]),let envelope=try? JSONDecoder().decode(SignedEnvelope.self,from:raw) {report.reputation?[ip]=envelope}
                    }
                }
                try Task.checkCancellation()
                guard let index=self.profiles.firstIndex(where:{$0.id==profile.id}),try Data(contentsOf:file)==source else{throw ChengluError.message("订阅已改变，本次报告未应用。")}
                if diagnosticOnly {
                    try PrivateFiles.write(JSONEncoder().encode(report),to:Paths.root.appendingPathComponent("node-screening/\(profile.id.uuidString)-diagnosis.json"))
                    self.screeningReport=report
                    self.screeningProgress="线路体检完成：\(report.results.filter{$0.lineVerdict == .passed}.count)/\(report.results.count) 条通过。网站响应与 IP 信誉作为附加信息，不影响线路连通结论。"
                    self.log("线路基础检测完成",self.screeningProgress)
                    return
                }
                try PrivateFiles.write(JSONEncoder().encode(report),to:self.screeningFile(profile.id))
                self.screeningReport=report;self.profiles[index].screeningEnabled=true
                let previous=self.profiles[index].screenedExitIPv4
                let eligible=self.reputationExits(report)
                self.profiles[index].screenedExitIPv4=previous.flatMap{eligible.contains($0) ? $0 : nil} ?? eligible.first
                self.save();self.screeningProgress="线路体检完成：\(report.results.filter{$0.lineVerdict == .passed}.count)/\(report.results.count) 条通过；网站响应与信誉结果见附加检查。"
                self.log("节点筛选完成","基础检测通过 \(report.results.filter{$0.verdict == .passed}.count)/\(report.results.count) 条，信誉准入出口 \(eligible.count) 个。")
            } catch is CancellationError {self.screeningProgress="已取消，本次未应用；之前的报告保留。"}
            catch {self.screeningProgress="";self.screeningFailure="检测未完成，原报告保留。\n" + error.localizedDescription}
        }
    }
    func screeningReportCurrent(_ profile:Profile)->Bool {
        guard let report=screeningReport,let source=try? Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName)) else{return false}
        return report.current(source:source,profileID:profile.id)
    }
    func connectScreenedProfile(_ profile:Profile)async {
        guard screeningSelectionAllowed,screeningReportCurrent(profile),let current=profiles.first(where:{$0.id==profile.id}),let ip=current.screenedExitIPv4,let report=screeningReport,reputationExits(report).contains(ip) else{errorMessage="请先完成当前订阅的检测并选择有效出口。";return}
        preferences.selectedProfileID=profile.id;save();await connect()
    }
    func selectScreenedExit(_ ip:String,profile:Profile) {
        guard screeningSelectionAllowed,screeningReportCurrent(profile),let report=screeningReport,reputationExits(report).contains(ip),let index=profiles.firstIndex(where:{$0.id==profile.id}) else{return}
        profiles[index].screenedExitIPv4=ip;save();let current=profiles[index];Task{await loadCatalog(current)}
    }
    func screenedProvider(_ profile:Profile)async throws->(Data,String?) {
        let source=try Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName))
        if profile.managedExitID != nil,BusinessRuntime.shared.websiteManaged,systemProtectionActive,["preactivation","blocked"].contains(guardStatus.phase) {
            // This is only a sanitized UI seed. The privileged start/switch path
            // fetches a fresh signed configuration and replaces all supplied nodes.
            return (source,nil)
        }
        if let exitID=profile.managedExitID,BusinessRuntime.shared.websiteManaged {
            let id=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
            guard let device=UUID(uuidString:id) else{throw ChengluError.message("设备绑定无效。")}
            let raw=try await BusinessRuntime.shared.request("/device/config",token:KeychainStore.get(device))
            let envelope=try JSONDecoder().decode(SignedEnvelope.self,from:raw)
            let revision=(try? String(contentsOf:Paths.root.appendingPathComponent("business-config-revision"),encoding:.utf8)).flatMap(Int.init) ?? 0
            let verified=try ManagedConfig.verify(envelope,publicKeyPEM:BusinessRuntime.shared.publicKey(),deviceID:id,minimumRevision:revision)
            if verified.trustedManagedExit(exitID),let provider=verified.providers[exitID]{return (provider,verified.exits.first{$0.id==exitID}?.expectedIPv4)}
        }
        // User-supplied exits retain all local and signed reputation admission checks.
        guard let report=try? JSONDecoder().decode(NodeScreeningReport.self,from:Data(contentsOf:screeningFile(profile.id))),let ip=profile.screenedExitIPv4 else{throw ChengluError.message("此配置尚无可用筛选结果，请在配置菜单中打开“检测与筛选节点”。")}
        guard reputationExits(report).contains(ip) else{throw ChengluError.message("IP 信誉未通过、未配置、地区观测不一致或已过期，请重新检测；不会使用未确认的出口。")}
        let nodes=try NodeScreeningPolicy.rawNodes(await ProtectionBridge.rawProvider(source))
        return (try NodeScreeningPolicy.filtered(nodes,report:report,source:source,profileID:profile.id,exit:ip),ip)
    }
    func reputationReceipt(_ report:NodeScreeningReport,ip:String)->NodeReputationReceipt? {
        guard let envelope=report.reputation?[ip],let id=try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8),let key=try? BusinessRuntime.shared.publicKey() else{return nil}
        return try? NodeReputationReceipt.verify(envelope,keyPEM:key,deviceID:id,report:report,ip:ip)
    }
    func confirmedScreeningRisk(_ row:NodeScreeningResult,report:NodeScreeningReport)->String? {
        guard let ip=row.ipv4,let profile=profiles.first(where:{$0.id==report.profileID}),
              let source=try? Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName)) else{return nil}
        let signed=(try? Data(contentsOf:screeningFile(profile.id))).flatMap{try? JSONDecoder().decode(NodeScreeningReport.self,from:$0)}
        for candidate in [report,signed].compactMap({$0}) where candidate.current(source:source,profileID:profile.id) && candidate.sourceDigest==report.sourceDigest {
            if candidate.results.contains(where:{$0.id==row.id && $0.ipv4==ip}),let receipt=reputationReceipt(candidate,ip:ip),receipt.verdict=="excluded"{return receipt.reason}
        }
        return nil
    }
    func reputationExits(_ report:NodeScreeningReport)->[String] {
        report.exits.filter{ip in guard let r=reputationReceipt(report,ip:ip) else{return false};return r.eligibleForConnection && (r.country==nil || report.results.filter{$0.verdict == .passed && $0.ipv4==ip}.allSatisfy{$0.country==r.country})}
    }
    var currentExitTimezone:String? {
        if phase.isConnected,detectedTimezoneSession==timezoneConnectionKey,let zone=detectedExitTimezone{return zone}
        guard let profile=selectedProfile,let ip=profile.screenedExitIPv4,
              let source=try? Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName)),
              let data=try? Data(contentsOf:screeningFile(profile.id)),
              let report=try? JSONDecoder().decode(NodeScreeningReport.self,from:data),report.current(source:source,profileID:profile.id),
              let receipt=reputationReceipt(report,ip:ip),receipt.eligibleForConnection,
              let zone=receipt.timezone,TimeZone(identifier:zone) != nil else{return nil}
        if systemProtectionActive && guardStatus.exitIPv4 != ip{return nil}
        return zone
    }
    var timezoneDetail:String {
        let local=ExitTimezone.displayName(TimeZone.autoupdatingCurrent.identifier)
        guard let zone=currentExitTimezone else{return "系统时区：\(local)。尚未确认当前出口时区，请连接后重试同步。"}
        return "系统：\(local) · 出口时区：\(ExitTimezone.displayName(zone)) · " + (ExitTimezone.matches(zone)==true ? "当前UTC偏移一致（含夏令时）" : "当前UTC偏移不一致")
    }
}

struct NodeScreeningView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let profile: Profile
    @LocalState private var target = ScreeningTarget.claude
    @LocalState private var confirmScan=false
    @LocalState private var verdictFilter = "all"

    var report: NodeScreeningReport? {
        model.screeningReport?.profileID == profile.id ? model.screeningReport : nil
    }

    private var canStartScan:Bool {!model.screeningActionsBusy}
    private var needsPause:Bool {model.phase.isConnected || (model.systemProtectionActive && !model.preactivationActive && model.guardStatus.phase != "blocked")}

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("线路体检 · 节点连通性")
                            .font(.system(size: 24, weight: .semibold))
                        StatusPill(text: profile.name, icon: profile.isSubscription ? "link" : "doc.text", tone: .accent)
                    }
                    Text("在此窗口逐条检测节点，不打开浏览器隐私检测页。三次公网请求成功、出口 IPv4 一致即为线路体检通过；网站验证与 IP 信誉另外记录。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button("关闭") { dismiss() }
                    .disabled(model.screeningActionsBusy)
            }

            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        HStack(spacing: 8) {
                            Text("目标入口")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("目标入口", selection: $target) {
                                ForEach(ScreeningTarget.supported) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .accessibilityIdentifier("screening-target")
                            .frame(width: 240)
                            .disabled(model.screeningActionsBusy)
                        }

                        Spacer()

                        if model.screeningBusy {
                            Button("取消检测") { model.screeningTask?.cancel() }
                        }

                        if !model.systemProtectionActive && !needsPause {
                            Button("附加网站与信誉检查") { model.scanProfile(profile,target:target,diagnosticOnly:false) }
                                .disabled(!canStartScan)
                                .help("可选检查；需要客户端授权。附加结果不改变线路体检结论。")
                        }

                        Button {
                            if needsPause {confirmScan=true}
                            else{model.scanProfile(profile,target:target,diagnosticOnly:true)}
                        } label: {
                            Label(model.screeningBusy ? "正在检测…" : model.screeningPreparing ? "正在准备…" : needsPause ? "暂停连接并检测节点" : "检测这些节点", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("screening-start")
                        .disabled(!canStartScan)
                    }

                    if needsPause {
                        Label("检测全部线路需要暂时中断当前连接；全机防护会保持阻断。检测完成或取消后，可在这里恢复连接。",systemImage:"info.circle")
                            .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }else{
                        Text(model.systemProtectionActive ? "检测期间保持系统阻断，只允许检测请求通过候选线路；结束后可连接所选线路。" : "检测不会自动切换系统线路。报告 24 小时内有效；网站响应与 IP 信誉分别展示。")
                            .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    if !canStartScan && !model.screeningBusy && !model.screeningPreparing && !model.screeningBrowserBusy {
                        Text("当前有连接或检查操作进行中，请完成后重试。").font(.system(size:12)).foregroundStyle(Style.caution)
                    }
                    if model.screeningReturnProfileID != nil && !model.phase.isConnected {
                        Button("恢复检测前的连接"){Task{await model.reconnectAfterScreening()}}
                            .disabled(model.screeningActionsBusy)
                    }

                    if model.screeningBindingMissing {
                        VStack(alignment:.leading,spacing:8) {
                            Text(model.systemProtectionActive ? "附加信誉检查需要客户端授权；线路体检可先执行，现有防护保持运行。" : "线路体检无需额外绑定；连接线路与附加信誉检查需要客户端授权。")
                                .font(.system(size:12.5)).foregroundStyle(Style.caution)
                            Button("输入激活码") {
                                dismiss()
                                model.clientActivated=false;model.activationChecked=true
                            }.disabled(model.screeningActionsBusy)
                        }
                    }
                    if let failure=model.screeningFailure {
                        Label(failure,systemImage:"exclamationmark.circle")
                            .font(.system(size:12.5)).foregroundStyle(Style.caution)
                            .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                    }

                    if !model.screeningProgress.isEmpty {
                        HStack(spacing: 8) {
                            if model.screeningBusy || model.screeningPreparing || model.screeningBrowserBusy { ProgressView().controlSize(.small) }
                            Text(model.screeningProgress)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Style.accent)
                        }
                        .padding(.top, 2)
                    }
                }
            }

            SubscriptionLinesView(profile:profile)

            if let report {
                let eligibleExits = model.reputationExits(report)
                let passedCount = report.results.filter { $0.lineVerdict == .passed }.count
                let unknownCount = report.results.filter { $0.lineVerdict == .unknown }.count
                let excludedCount = report.results.filter { $0.lineVerdict == .excluded }.count
                let selectedIP = model.profiles.first(where: { $0.id == profile.id })?.screenedExitIPv4 ?? ""

                SurfaceCard(padding: 16, borderTone: passedCount>0 ? Style.accent.opacity(0.28) : Style.caution.opacity(0.35)) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("线路体检结果")
                                .font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Text("报告 \(report.id.uuidString.prefix(8)) · \(report.target.title) · \(report.measuredAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        Text("\(passedCount)/\(report.results.count) 条线路体检通过 · \(unknownCount) 条未完成 · \(excludedCount) 条异常")
                            .font(.system(size:12)).foregroundStyle(.secondary)
                        if !model.screeningReportCurrent(profile) {
                            Text("以下为上次实测结果，已过期或订阅有变化，不代表当前状态。新导入和更新订阅会自动体检；可在这里重新检测。").font(.system(size:12)).foregroundStyle(Style.caution)
                        }else if report.target != target {
                            Text("下方是上次 \(report.target.title) 的结果。点击“开始检测”后才会生成 \(target.title) 的新报告。").font(.system(size:12)).foregroundStyle(.secondary)
                        }
                        if !eligibleExits.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(eligibleExits, id: \.self) { ip in
                                        let lineCount = report.results.filter { $0.verdict == .passed && $0.ipv4 == ip }.count
                                        let region = report.results.first { $0.ipv4 == ip }?.country ?? "地区待确认"
                                        let isPicked = selectedIP == ip
                                        Button {
                                            model.selectScreenedExit(ip, profile: profile)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 5) {
                                                HStack(spacing: 6) {
                                                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                                                        .foregroundStyle(isPicked ? Style.accent : .secondary)
                                                    Text(ip)
                                                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                                }
                                                Text("\(region) · \(lineCount) 条同出口线路")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.secondary)
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                            .background(isPicked ? Style.accent.opacity(0.12) : Style.surfaceMuted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(isPicked ? Style.accent : Style.separator, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(!model.screeningSelectionAllowed || !model.screeningReportCurrent(profile))
                                    }
                                }
                            }

                            HStack {
                                Text("默认固定线路，故障时保持阻断；仅手动开启自动优选后，才在所选 IP 组内切换。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    Task {
                                        await model.connectScreenedProfile(profile)
                                        if model.errorMessage == nil { dismiss() }
                                    }
                                } label: {
                                    Label("连接所选出口", systemImage: "power")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!model.screeningSelectionAllowed || !model.screeningReportCurrent(profile) || selectedIP.isEmpty)
                            }
                        } else {
                            Label("网站浏览器验证与 IP 信誉单独展示，不计入线路体检是否通过。", systemImage: "info.circle")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack {
                    Picker("筛选结果", selection: $verdictFilter) {
                        Text("全部 (\(report.results.count))").tag("all")
                        Text("体检通过 (\(passedCount))").tag("passed")
                        Text("未完成 (\(unknownCount))").tag("unknown")
                        Text("线路异常 (\(excludedCount))").tag("excluded")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 490)
                    Spacer()
                    Text("原始订阅保留未删改")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                let filteredRows = report.results.filter { row in
                    switch verdictFilter {
                    case "passed": return row.lineVerdict == .passed
                    case "unknown": return row.lineVerdict == .unknown
                    case "excluded": return row.lineVerdict == .excluded
                    default: return true
                    }
                }

                LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(filteredRows.enumerated()), id: \.offset) { _, row in
                            let verdict=row.lineVerdict
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: verdict == .passed ? "checkmark.circle.fill" : verdict == .unknown ? "clock.badge.questionmark" : "xmark.octagon.fill")
                                    .foregroundStyle(verdict == .passed ? Style.accent : verdict == .unknown ? Style.caution : Style.danger)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(row.name)
                                            .font(.system(size: 13.5, weight: .semibold))
                                        if let ip = row.ipv4 {
                                            Text(ip + " · " + (row.country ?? "地区待确认"))
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        if !row.latencies.isEmpty {
                                            let avg = Int((row.latencies.reduce(0, +) / Double(row.latencies.count)) * 1000)
                                            Text("均值 \(avg) ms")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        if let code = row.httpStatus {
                                            Text("HTTP \(code)")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(row.lineDetail)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    if let risk=model.confirmedScreeningRisk(row,report:report) {
                                        Label("IP 信誉已确认风险，连接受限："+risk,systemImage:"exclamationmark.triangle.fill")
                                            .font(.system(size:12)).foregroundStyle(Style.danger)
                                    }
                                    DisclosureGroup("网站访问与 IP 信誉（可选）") {
                                        VStack(alignment:.leading,spacing:8) {
                                    if let ip = row.ipv4 {
                                        let receipt = model.reputationReceipt(report, ip: ip)
                                        Text(receipt.map { "IP 信誉（附加）：" + $0.reason } ?? "IP 信誉（可选）：本次未取得结果，不影响线路连通结论。")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(receipt?.verdict == "excluded" ? Style.danger : Color.secondary)
                                    }
                                    Text("\(report.target.title)（附加）："+row.siteDetail).font(.system(size:11.5)).foregroundStyle(.secondary)
                                    if row.siteNeedsBrowser && verdict != .excluded {
                                        ScreeningBrowserActions(row:row,report:report).environmentObject(model)
                                    }
                                        }.padding(.top,6)
                                    }.font(.system(size:12))
                                    if verdict == .unknown {
                                        Text("未取得完整的线路测量结果。请检查节点地址、端口及网络后点击“开始检测”重试。")
                                            .font(.system(size:12)).foregroundStyle(Style.accent).fixedSize(horizontal:false,vertical:true)
                                    }else if verdict == .excluded {
                                        Text("此线路未纳入筛选。请查看具体原因，并在订阅明细中选择其他线路或更新订阅后复检。")
                                            .font(.system(size:12)).foregroundStyle(Style.caution).fixedSize(horizontal:false,vertical:true)
                                    }
                                }
                                Spacer()
                                StatusPill(
                                    text: verdict == .passed ? (model.screeningReportCurrent(profile) ? "线路体检通过" : "上次体检通过") : verdict == .excluded ? "线路异常" : "检测未完成",
                                    tone: verdict == .passed ? .accent : verdict == .unknown ? .caution : .danger
                                )
                            }
                            .padding(12)
                            .background(Style.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Style.separator, lineWidth: 1))
                        }
                    }
            } else {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(Style.accent)
                    Text("尚无当前配置的体检结果")
                        .font(.system(size: 17, weight: .semibold))
                    Text("导入和更新订阅后自动体检。检测中断时配置仍会保留；点击“开始检测”可重试。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }
                .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(24)
        }
        .frame(width: 900, height: 680)
        .background(Style.background)
        .tint(Style.accent)
        .onAppear { model.loadScreening(profile);if let report,ScreeningTarget.supported.contains(report.target){target=report.target} }
        .interactiveDismissDisabled(model.screeningActionsBusy)
        .alert("暂停当前连接并检测？",isPresented:$confirmScan) {
            Button("取消",role:.cancel){}
            Button("暂停并开始检测"){Task{await model.prepareScreening(profile,target:target)}}
        }message:{Text(model.systemProtectionActive ? "当前应用会暂时断网，系统防护继续阻断普通流量。检测完成或取消后，点击“恢复检测前的连接”恢复；不会自动切换出口。" : "将断开当前代理连接并恢复系统原网络，再逐条检测。检测结束后可恢复原配置连接。")}

    }
}
