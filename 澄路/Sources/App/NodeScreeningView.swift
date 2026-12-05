import SwiftUI

extension AppModel {
    func screeningFile(_ id:UUID)->URL{Paths.root.appendingPathComponent("node-screening/\(id.uuidString).json")}
    func loadScreening(_ profile:Profile) {
        screeningReport=(try? Data(contentsOf:screeningFile(profile.id))).flatMap{try? JSONDecoder().decode(NodeScreeningReport.self,from:$0)}
        screeningProgress=""
    }
    func scanProfile(_ profile:Profile,target:ScreeningTarget) {
        guard !screeningBusy,!importBusy,!phase.isBusy,!phase.isConnected,(!systemProtectionActive || preactivationActive || guardStatus.phase=="blocked"),!guardBusy else{errorMessage="请先进入开通前阻断或手动阻断，再检测节点。系统防护将保持开启。";return}
        importBusy=true;screeningBusy=true;screeningProgress="正在准备独立检测…"
        screeningTask=Task { [weak self] in
            guard let self else{return}
            defer{self.importBusy=false;self.screeningBusy=false;self.screeningTask=nil}
            do {
                let file=Paths.profiles.appendingPathComponent(profile.fileName),source=try Data(contentsOf:file)
                let nodes=try NodeScreeningPolicy.rawNodes(await ProtectionBridge.rawProvider(source))
                var management:ScreeningManagement?
                if BusinessRuntime.shared.websiteManaged {
                    let authority=try WebsiteAuthority.read(BusinessRuntime.shared.folder)
                    // Local HTTP authorities are test environments, never root network exceptions.
                    if authority.localTest != true {
                        let id=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
                        guard let device=UUID(uuidString:id) else{throw ChengluError.message("请先绑定本机设备。")}
                        management=ScreeningManagement(origin:authority.origin,publicKeyPEM:authority.publicKeyPEM,deviceID:id,deviceToken:try KeychainStore.get(device,allowInteraction:false))
                        try management?.validate()
                    }
                }else{
                    await BusinessRuntime.shared.start()
                    let health=try JSONSerialization.jsonObject(with:await BusinessRuntime.shared.request("/health")) as? [String:Any]
                    guard health?["screeningChannel"] as? String=="encrypted-v1" else{throw ChengluError.message("本机业务后台需要更新。请到业务中心点击“重启后台”后重新检测，阻断防护可保持开启。")}
                    let id=try String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8)
                    guard let device=UUID(uuidString:id) else{throw ChengluError.message("请先绑定本机设备。")}
                    management=ScreeningManagement(origin:LocalScreeningChannel.origin,publicKeyPEM:try BusinessRuntime.shared.publicKey(),deviceID:id,deviceToken:try KeychainStore.get(device,allowInteraction:false),localSandbox:true)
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
                if management==nil,let rawID=try? String(contentsOf:Paths.root.appendingPathComponent("business-device-id"),encoding:.utf8),let device=UUID(uuidString:rawID),let token=try? KeychainStore.get(device,allowInteraction:false) {
                    await BusinessRuntime.shared.start()
                    for ip in report.exits {
                        try Task.checkCancellation();self.screeningProgress="正在查询 \(ip) 的 IP 信誉…"
                        if let raw=try? await BusinessRuntime.shared.request("/device/screening-reputation",token:token,body:["ip":ip,"sourceDigest":report.sourceDigest,"reportId":report.id.uuidString]),let envelope=try? JSONDecoder().decode(SignedEnvelope.self,from:raw) {report.reputation?[ip]=envelope}
                    }
                }
                try Task.checkCancellation()
                guard let index=self.profiles.firstIndex(where:{$0.id==profile.id}),try Data(contentsOf:file)==source else{throw ChengluError.message("订阅已改变，本次报告未应用。")}
                try PrivateFiles.write(JSONEncoder().encode(report),to:self.screeningFile(profile.id))
                self.screeningReport=report;self.profiles[index].screeningEnabled=true
                let previous=self.profiles[index].screenedExitIPv4
                let eligible=self.reputationExits(report)
                self.profiles[index].screenedExitIPv4=previous.flatMap{eligible.contains($0) ? $0 : nil} ?? eligible.first
                self.save();self.screeningProgress=eligible.isEmpty ? "检测已结束，暂时没有同时通过基础检查和真实信誉检测的出口。请检查免费检测数据状态与设备绑定。" : "检测完成。未通过或待复检的线路已排除，原始订阅保留。"
                self.log("节点筛选完成","基础检测通过 \(report.results.filter{$0.verdict == .passed}.count)/\(report.results.count) 条，信誉准入出口 \(eligible.count) 个。")
            } catch is CancellationError {self.screeningProgress="已取消，本次未应用；之前的报告保留。"}
            catch {self.screeningProgress="检测未完成，原报告保留。";self.errorMessage=error.localizedDescription}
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
        profiles[index].screenedExitIPv4=ip;save()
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

struct NodeScreeningView:View {
    @EnvironmentObject var model:AppModel
    @Environment(\.dismiss) private var dismiss
    let profile:Profile
    @LocalState private var target=ScreeningTarget.claude
    var report:NodeScreeningReport?{model.screeningReport?.profileID==profile.id ? model.screeningReport : nil}
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack{Text("检测与筛选节点").font(.title2.bold());Spacer();Button("关闭"){dismiss()}.disabled(model.screeningBusy)}
            Text(profile.name).foregroundStyle(.secondary)
            Text("逐条检测IPv4出口和HTTPS入口。结果只代表本次样本，不证明IP纯净、可登录或不会封号。订阅地址与节点凭据不会发送给检测站点；探测站点会看到所用节点的出口IP。").font(.callout)
            HStack {
                Text("目标：Claude").frame(width:140)
                Button("开始检测并筛选"){model.scanProfile(profile,target:target)}.buttonStyle(.borderedProminent).disabled(model.screeningBusy || (model.systemProtectionActive && !model.preactivationActive && model.guardStatus.phase != "blocked") || model.phase.isConnected || model.phase.isBusy)
                if model.screeningBusy{Button("取消检测"){model.screeningTask?.cancel()}}
            }
            Text("最多 6 组并发探测。可在开通前阻断或手动阻断中检测，无需撤除防护。新连接需要 24 小时内的基础报告和签名信誉；已连接且出口未变时后台续期，明确高风险或出口漂移会阻断。").font(.caption).foregroundStyle(.secondary)
            if !model.screeningProgress.isEmpty{Text(model.screeningProgress).font(.callout)}
            if let report {
                Text("报告 \(report.id.uuidString.prefix(8)) · \(report.target.title) · \(report.measuredAt.formatted())").font(.caption).foregroundStyle(.secondary)
                Text("默认免费基础筛查：ASN 网络归属与公开风险名单，不是住宅 IP 认证。IPQS 阈值属于本产品策略，不是 Claude 平台规则。需要绑定本机设备；数据不足或过期会待复检。结果不保证可用或不封号，也不自动授予保障。").font(.callout).foregroundStyle(.secondary)
                if !model.reputationExits(report).isEmpty {
                    Picker("使用固定出口",selection:Binding(get:{model.profiles.first(where:{$0.id==profile.id})?.screenedExitIPv4 ?? ""},set:{model.selectScreenedExit($0,profile:profile)})) {
                        ForEach(model.reputationExits(report),id:\.self){ip in Text(ip+"（\(report.results.filter{$0.verdict == .passed && $0.ipv4==ip}.count) 条线路）").tag(ip)}
                    }.disabled(!model.screeningSelectionAllowed || !model.screeningReportCurrent(profile))
                    Button("连接所选出口"){Task{await model.connectScreenedProfile(profile)}}.disabled(!model.screeningSelectionAllowed || !model.screeningReportCurrent(profile))
                    Text("选择仅保存候选出口；点击“连接所选出口”才加载该 IP 组内通过的线路。系统防护核对实际出口，失效时不自动切到其他出口。").font(.caption).foregroundStyle(.secondary)
                }else{Text("没有符合当前检测条件的出口，连接将保持停止。可以检查网络后重新检测。").foregroundStyle(.orange)}
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:14) {
                        ForEach(Array(report.results.enumerated()),id:\.offset) {_,row in
                            VStack(alignment:.leading,spacing:4) {
                                HStack {
                                    Text(row.name).fontWeight(.semibold)
                                    Spacer()
                                    Text(row.title).foregroundStyle(row.verdict == .passed ? Color.green : Color.orange)
                                }
                                Text(row.reason).font(.caption)
                                if let ip=row.ipv4{Text(ip+" · "+(row.country ?? "地区未确认")).font(.caption).foregroundStyle(.secondary)}
                                if row.verdict == .passed,let ip=row.ipv4{Text(model.reputationReceipt(report,ip:ip).map{"IP 信誉："+$0.reason} ?? "IP 信誉未确认或已过期，暂不使用。").font(.caption).foregroundStyle(.orange)}
                            }
                        }
                    }
                }.frame(maxHeight:.infinity)
            } else {Spacer();Text("尚无检测报告。自带节点需先完成筛选；官网分配且通过服务端签名验证的托管出口可直接连接。").foregroundStyle(.secondary);Spacer()}
        }.padding(24).frame(width:760,height:660).onAppear{model.loadScreening(profile)}.interactiveDismissDisabled(model.screeningBusy)
    }
}
