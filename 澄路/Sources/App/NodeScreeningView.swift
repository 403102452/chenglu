import SwiftUI

extension AppModel {
    func screeningFile(_ id:UUID)->URL{Paths.root.appendingPathComponent("node-screening/\(id.uuidString).json")}
    func loadScreening(_ profile:Profile) {
        screeningReport=(try? Data(contentsOf:screeningFile(profile.id))).flatMap{try? JSONDecoder().decode(NodeScreeningReport.self,from:$0)}
        screeningProgress="";screeningFailure=nil
    }
    func profileScreeningSummary(_ profile: Profile) -> (badge: String, detail: String, tone: Tone, ready: Bool) {
        if profile.managedExitID != nil && BusinessRuntime.shared.websiteManaged {
            return ("官网托管出口", "服务端签名下发，无需手动筛选", .accent, true)
        }
        guard let source = try? Data(contentsOf: Paths.profiles.appendingPathComponent(profile.fileName)),
              let data = try? Data(contentsOf: screeningFile(profile.id)),
              let report = try? JSONDecoder().decode(NodeScreeningReport.self, from: data) else {
            return ("可直接连接", "激活后使用固定线路；站点与信誉体检可单独执行", .caution, FileManager.default.fileExists(atPath:Paths.profiles.appendingPathComponent(profile.fileName).path))
        }
        guard report.current(source: source, profileID: profile.id) else {
            return ("体检待更新", "订阅已变更或超过 24 小时；可固定连接并重新体检", .caution, true)
        }
        let eligible = reputationExits(report)
        if let ip = profile.screenedExitIPv4, eligible.contains(ip) {
            let count = report.results.filter { $0.verdict == .passed && $0.ipv4 == ip }.count
            return ("已锁定 \(ip)", "\(report.target.title) 准入 · 同出口 \(count) 条线路可用", .accent, true)
        }
        if !eligible.isEmpty {
            return ("待选出口 IP", "已有 \(eligible.count) 个候选出口通过，请打开筛选确认", .caution, false)
        }
        return ("体检待确认", "站点或信誉未全部确认；可固定连接，已确认高风险仍会排除", .caution, true)
    }
    var screeningBindingMissing:Bool {
        (try? ScreeningBinding.deviceID(at:Paths.root.appendingPathComponent("business-device-id"))) == nil
    }
    private func screeningDeviceToken(_ device:UUID)throws->String {
        do{return try KeychainStore.get(device,allowInteraction:false)}
        catch{throw ChengluError.message("客户端授权凭据不可读取，请重新输入激活码；无需重新导入订阅。")}
    }
    func scanProfile(_ profile:Profile,target:ScreeningTarget,diagnosticOnly:Bool=false) {
        guard !diagnosticOnly || !systemProtectionActive else{screeningFailure="系统防护开启时请使用完整检测与筛选。";return}
        guard !screeningBusy,!importBusy,!phase.isBusy,!phase.isConnected,(!systemProtectionActive || preactivationActive || guardStatus.phase=="blocked"),!guardBusy else{screeningFailure="请先进入开通前阻断或手动阻断，再检测节点。系统防护将保持开启。";return}
        screeningFailure=nil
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
                    self.screeningProgress="正在检测线路连通性；本次不签发连接准入。"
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
                    guard target == .claude else{throw ChengluError.message("保护态筛选目前仅支持 Claude。")}
                    try await ProtectionBridge.ensureInstalled()
                    let session=try ProtectedScreeningSession(id:UUID().uuidString,profileID:profile.id.uuidString,sourceDigest:NodeScreeningPolicy.digest(source))
                    do {
                        var extra:[String:Any]=["jobID":session.id.uuidString,"profileID":profile.id.uuidString,"sourceDigest":session.sourceDigest]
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
                    for ip in report.exits {
                        try Task.checkCancellation();self.screeningProgress="正在查询 \(ip) 的 IP 信誉…"
                        if let raw=try? await BusinessRuntime.shared.request("/device/screening-reputation",token:token,body:["ip":ip,"sourceDigest":report.sourceDigest,"reportId":report.id.uuidString]),let envelope=try? JSONDecoder().decode(SignedEnvelope.self,from:raw) {report.reputation?[ip]=envelope}
                    }
                }
                try Task.checkCancellation()
                guard let index=self.profiles.firstIndex(where:{$0.id==profile.id}),try Data(contentsOf:file)==source else{throw ChengluError.message("订阅已改变，本次报告未应用。")}
                if diagnosticOnly {
                    try PrivateFiles.write(JSONEncoder().encode(report),to:Paths.root.appendingPathComponent("node-screening/\(profile.id.uuidString)-diagnosis.json"))
                    self.screeningReport=report
                    self.screeningProgress="线路检测完成：基础检查通过 \(report.results.filter{$0.verdict == .passed}.count)/\(report.results.count) 条。此结果不含签名信誉准入，不改变已锁定出口；激活后可固定连接；站点体检与信誉结论分别展示。"
                    self.log("线路基础检测完成",self.screeningProgress)
                    return
                }
                try PrivateFiles.write(JSONEncoder().encode(report),to:self.screeningFile(profile.id))
                self.screeningReport=report;self.profiles[index].screeningEnabled=true
                let previous=self.profiles[index].screenedExitIPv4
                let eligible=self.reputationExits(report)
                self.profiles[index].screenedExitIPv4=previous.flatMap{eligible.contains($0) ? $0 : nil} ?? eligible.first
                self.save();self.screeningProgress=eligible.isEmpty ? "检测已结束，暂时没有同时通过基础检查和真实信誉检测的出口。请查看站点响应及信誉数据；这不代表订阅本身无法连接。" : "检测完成。未通过或待复检的线路已排除，原始订阅保留。"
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
    func reputationExits(_ report:NodeScreeningReport)->[String] {
        report.exits.filter{ip in guard let r=reputationReceipt(report,ip:ip) else{return false};return r.eligibleForConnection && (r.country==nil || report.results.filter{$0.verdict == .passed && $0.ipv4==ip}.allSatisfy{$0.country==r.country})}
    }
    var currentExitTimezone:String? {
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
        let local=TimeZone.autoupdatingCurrent.identifier
        guard let zone=currentExitTimezone else{return "系统时区：\(local)。缺少当前出口的有效时区数据，仅显示系统时区；不要求据此更改。"}
        return "系统：\(local) · 出口时区：\(zone) · " + (ExitTimezone.matches(zone)==true ? "当前UTC偏移一致（含夏令时）" : "当前UTC偏移不一致")
    }
}

struct NodeScreeningView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let profile: Profile
    @LocalState private var target = ScreeningTarget.claude
    @LocalState private var verdictFilter = "all"

    var report: NodeScreeningReport? {
        model.screeningReport?.profileID == profile.id ? model.screeningReport : nil
    }

    private var canStartScan: Bool {
        !model.screeningBusy && !model.importBusy && !model.guardBusy && (!model.systemProtectionActive || model.preactivationActive || model.guardStatus.phase == "blocked") && !model.phase.isConnected && !model.phase.isBusy
    }

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("检测与筛选节点")
                            .font(.system(size: 24, weight: .semibold))
                        StatusPill(text: profile.name, icon: profile.isSubscription ? "link" : "doc.text", tone: .accent)
                    }
                    Text("使用独立回环内核探测公网 IPv4 一致性、目标 HTTPS 可达性与签名 IP 信誉。Hysteria2 跳跃端口固定为订阅范围内的首个端口，确保与系统防护规则一致。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button("关闭") { dismiss() }
                    .disabled(model.screeningBusy)
            }

            SurfaceCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        HStack(spacing: 8) {
                            Text("目标入口")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Picker("目标入口", selection: $target) {
                                ForEach(ScreeningTarget.allCases) { item in
                                    Text(item.title).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 170)
                            .disabled(model.systemProtectionActive)
                        }

                        Spacer()

                        if model.screeningBusy {
                            Button("取消检测") { model.screeningTask?.cancel() }
                        }

                        if !model.systemProtectionActive {
                            Button("仅检测线路") { model.scanProfile(profile,target:target,diagnosticOnly:true) }
                                .disabled(!canStartScan)
                                .help("仅检查连通性；不会查询签名信誉或自动切换线路。")
                        }

                        Button {
                            model.scanProfile(profile, target: model.systemProtectionActive ? .claude : target)
                        } label: {
                            Label(model.screeningBusy ? "正在探测…" : "开始检测并筛选", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStartScan)
                    }

                    if !canStartScan && !model.screeningBusy {
                        Label("请先断开当前活动连接（或保持在开通前阻断 / 故障阻断态）再启动节点检测。", systemImage: "info.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(Style.caution)
                    } else if model.systemProtectionActive {
                        Text("当前处于系统阻断保护态，并发探测期间普通应用仍保持阻断（保护态仅固定检测 Claude 入口）。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("最多 6 组并发探测，订阅地址与节点凭据绝不发往外部检测站；报告 24 小时内有效；客户端激活后自动取得签名授权。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    if model.screeningBindingMissing {
                        VStack(alignment:.leading,spacing:8) {
                            Text(model.systemProtectionActive ? "客户端尚未激活。请输入激活码后再运行签名体检；当前阻断继续保持。" : "客户端尚未激活。请输入激活码，无需单独绑定设备。")
                                .font(.system(size:12.5)).foregroundStyle(Style.caution)
                            Button("输入激活码") {
                                dismiss()
                                model.clientActivated=false;model.activationChecked=true
                            }.disabled(model.screeningBusy)
                        }
                    }
                    if let failure=model.screeningFailure {
                        Label(failure,systemImage:"exclamationmark.circle")
                            .font(.system(size:12.5)).foregroundStyle(Style.caution)
                            .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                    }

                    if !model.screeningProgress.isEmpty {
                        HStack(spacing: 8) {
                            if model.screeningBusy { ProgressView().controlSize(.small) }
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
                let passedCount = report.results.filter { model.admission($0,report:report) == .passed }.count
                let unknownCount = report.results.filter { model.admission($0,report:report) == .unknown }.count
                let excludedCount = report.results.filter { model.admission($0,report:report) == .excluded }.count
                let selectedIP = model.profiles.first(where: { $0.id == profile.id })?.screenedExitIPv4 ?? ""

                SurfaceCard(padding: 16, borderTone: eligibleExits.isEmpty ? Style.caution.opacity(0.35) : Style.accent.opacity(0.28)) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("可选固定出口组（\(eligibleExits.count) 个通过信誉准入）")
                                .font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Text("报告 \(report.id.uuidString.prefix(8)) · \(report.target.title) · \(report.measuredAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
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
                            Label("当前没有同时通过三次出口一致性、入口可达性与签名 IP 信誉核验的出口。体检不影响已激活用户固定连接订阅；请查看各项原因，勿把未确认视为通过。", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Style.caution)
                        }
                    }
                }

                HStack {
                    Picker("筛选结果", selection: $verdictFilter) {
                        Text("全部 (\(report.results.count))").tag("all")
                        Text("可用 (\(passedCount))").tag("passed")
                        Text("待复检 (\(unknownCount))").tag("unknown")
                        Text("已隔离 (\(excludedCount))").tag("excluded")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 420)
                    Spacer()
                    Text("原始订阅保留未删改")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                let filteredRows = report.results.filter { row in
                    switch verdictFilter {
                    case "passed": return model.admission(row,report:report) == .passed
                    case "unknown": return model.admission(row,report:report) == .unknown
                    case "excluded": return model.admission(row,report:report) == .excluded
                    default: return true
                    }
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(filteredRows.enumerated()), id: \.offset) { _, row in
                            let verdict=model.admission(row,report:report)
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
                                    Text(row.reason)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    if row.verdict == .passed, let ip = row.ipv4 {
                                        let receipt = model.reputationReceipt(report, ip: ip)
                                        Text(receipt.map { "签名信誉回执：" + $0.reason } ?? "IP 信誉未确认或已过期，暂不纳入可用出口。")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(receipt?.eligibleForConnection == true ? Style.accent : Style.caution)
                                    }
                                }
                                Spacer()
                                StatusPill(
                                    text: verdict == .passed ? "可用" : verdict == .excluded ? "已筛除" : "待复检／待信誉",
                                    tone: verdict == .passed ? .accent : verdict == .unknown ? .caution : .danger
                                )
                            }
                            .padding(12)
                            .background(Style.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Style.separator, lineWidth: 1))
                        }
                    }
                }
                .frame(height: 260)
            } else {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(Style.accent)
                    Text("尚无当前配置的筛选报告")
                        .font(.system(size: 17, weight: .semibold))
                    Text("激活后可直接连接自带订阅并固定线路；站点验证、出口一致性与信誉检查在这里单独展示。")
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
        .onAppear { model.loadScreening(profile) }
        .interactiveDismissDisabled(model.screeningBusy)
    }
}
