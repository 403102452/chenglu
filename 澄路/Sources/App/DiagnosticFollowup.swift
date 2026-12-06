import SwiftUI

@MainActor struct DiagnosticRepairEffects {
    var prepare:(AppModel)async->Bool
    var rebuild:(AppModel)async->Bool
    var basic:(AppModel)async->Void
    var browser:(AppModel)async->Void
    var deep:(AppModel)async->Void
    var refresh:(AppModel)async->Void
    var browserRepair:(AppModel)async->Void
    static var live:Self{.init(prepare:{await $0.prepareDiagnosticProtection()},rebuild:{await $0.rebuildDiagnosticProtection()},basic:{await $0.runSecurityCheck(withinRepair:true)},browser:{await $0.browserSecurityCheck(withinRepair:true)},deep:{model in let started=model.automaticDeepCheckStarted;model.automaticDeepCheckStarted=false;await model.deepSecurityCheck(alreadyStarted:started,withinRepair:true)},refresh:{await $0.refreshGuardState()},browserRepair:{await $0.prepareDetectedBrowserRepair()})}
}

@MainActor
extension AppModel {
    var diagnosticActionsDisabled:Bool {screeningPreparing || screeningBrowserBusy || diagnosticRepairBusy || setupBusy || working || guardBusy || phase.isBusy || screeningBusy || preparingConnection || importBusy}

    func saveDiagnosticSummary(since:Date,stageFailures:[String:String]=[:]) {
        guard let report=DiagnosticResolution.combined(doctorReports,since:since,profileID:selectedProfile?.id,generation:guardStatus.generation,stageFailures:stageFailures) else{
            diagnosticRepairDetail="未取得同一连接下的完整基础报告，无法汇总。请稳定连接后重新检查。";return
        }
        doctorReports.insert(report,at:0);doctorReports=Array(doctorReports.prefix(100))
        diagnostics=report.networkItems;currentReportID=report.id
        diagnosticRepairDetail=DiagnosticResolution.summary(report)
        do{try PrivateFiles.write(JSONEncoder().encode(doctorReports),to:Paths.root.appendingPathComponent("doctor-reports.json"))}
        catch{diagnosticRepairDetail += " 检查结果已显示，但历史保存失败，请导出报告。"}
    }

    func resolveDiagnostics(effects:DiagnosticRepairEffects?=nil)async {
        guard !diagnosticActionsDisabled else{return}
        let effects=effects ?? .live
        diagnosticRepairBusy=true;diagnosticRepairDetail="1/4 正在准备防护，发现可修复问题后将自动处理…";errorMessage=nil
        defer{diagnosticRepairBusy=false}
        guard await effects.prepare(self) else {
            diagnosticRepairDetail="处理暂停："+(errorMessage ?? (showProxyConflict ? "需要处理当前其他代理冲突，再继续。":"请完成系统授权或选择线路后继续。"))
            return
        }
        let originalProfile=selectedProfile?.id,originalLine=selectedNode
        var attempted=[Diagnostic]()
        for attempt in 0...1 {
            let started=Date(),session=guardStatus.generation
            func unchanged()->Bool {phase.isConnected && guardStatusReadable && guardStatus.phase=="protected" && originalProfile==selectedProfile?.id && session==guardStatus.generation && originalLine==selectedNode}
            guard unchanged() else{diagnosticRepairDetail="线路发生变化，已停止处理；请在所需线路上重新检查。";return}
            var stageFailures=[String:String]()
            diagnosticRepairDetail="2/4 正在核对防护规则、路由与 DNS…";errorMessage=nil
            await effects.basic(self)
            guard unchanged() else{diagnosticRepairDetail="检查期间连接变化，已停止处理，分项结果已保留。";return}
            let basic=doctorReports.first{$0.startedAt>=started && $0.completedAt != nil && $0.profileID==originalProfile && $0.guardGeneration==session && ["常规检查","后台自动检查"].contains($0.kind)}
            guard let basic else{diagnosticRepairDetail="基础检查未生成本次报告，未执行设置变更。请重试检查。";return}
            let failures=DiagnosticRepairPolicy.networkFailures(basic.networkItems)
            if attempt==0 && !failures.isEmpty {
                attempted=failures;diagnosticRepairDetail="正在自动修复："+failures.map(\.title).joined(separator:"、")+"。将恢复当前线路后复测…"
                guard await effects.rebuild(self),selectedProfile?.id==originalProfile,selectedNode==originalLine else{diagnosticRepairDetail="自动修复未完成："+(errorMessage ?? "原线路尚未恢复，请检查授权或连接提示。");return}
                continue
            }
            diagnosticRepairDetail="3/4 正在实测浏览器出口…";errorMessage=nil
            await effects.browser(self)
            if let errorMessage{stageFailures["独立浏览器实测"]=errorMessage}
            guard unchanged() else{diagnosticRepairDetail="浏览器测试期间连接变化，已停止汇总。";return}
            diagnosticRepairDetail="4/4 正在执行一分钟物理接口检查…";errorMessage=nil
            await effects.deep(self)
            if let errorMessage{stageFailures["一分钟深度检查"]=errorMessage}
            await effects.refresh(self)
            guard unchanged() else{diagnosticRepairDetail="深度检查期间连接变化，已停止汇总。";return}
            guard let combined=DiagnosticResolution.combined(doctorReports,since:started,profileID:originalProfile,generation:session,stageFailures:stageFailures) else{diagnosticRepairDetail="本次报告不完整，请重试；未使用历史结果代替。";return}
            let remaining=DiagnosticRepairPolicy.networkFailures(combined.networkItems)
            if attempt==0 && !remaining.isEmpty {
                attempted=remaining;diagnosticRepairDetail="探针发现绕行，正在重建当前线路防护并自动复测…"
                guard await effects.rebuild(self),selectedProfile?.id==originalProfile,selectedNode==originalLine else{diagnosticRepairDetail="自动修复未完成："+(errorMessage ?? "原线路尚未恢复。");return}
                continue
            }
            saveDiagnosticSummary(since:started,stageFailures:stageFailures)
            let repaired=DiagnosticRepairPolicy.repaired(attempted,after:combined.networkItems)
            if !repaired.isEmpty {diagnosticRepairDetail="已自动修复并复测通过："+repaired.joined(separator:"、")+"。 "+diagnosticRepairDetail;log("自动修复防护完成",repaired.joined(separator:"、"))}
            if !attempted.isEmpty && repaired.count<attempted.count {diagnosticRepairDetail += " 已完成一次自动修复，仍有项目需要处理，未反复重连；具体原因见下方。"}
            if DiagnosticRepairPolicy.needsBrowserRepair(combined.networkItems){await effects.browserRepair(self)}
            navigateSetup(.checks);return
        }
    }

    func rebuildDiagnosticProtection()async->Bool {
        let profile=selectedProfile?.id,line=selectedNode
        guard profile != nil,!line.isEmpty else{errorMessage="未确认当前固定线路，无法自动重建。";return false}
        // Resume rebuilds the existing session behind PF's temporary block.
        // Do not restore ordinary Internet access between repair and reconnect.
        guard guardStatusReadable,guardStatus.phase=="protected" else{errorMessage="当前受保护会话已变化，自动修复已停止。";return false}
        errorMessage=nil
        await guardAction("resume")
        guard errorMessage==nil else{return false}
        do{try await refreshNodes()}catch{errorMessage="防护已重建，但未能确认原线路："+friendly(error);return false}
        let restored=phase.isConnected && guardStatusReadable && guardStatus.phase=="protected" && selectedProfile?.id==profile && selectedNode==line
        if !restored,errorMessage==nil{errorMessage="当前线路未恢复，未切换到其他节点。"}
        return restored
    }

    func prepareDetectedBrowserRepair()async {
        guard let browser=lastDiagnosticBrowserBundleID,BrowserProtection.supports(browser),!BrowserProtection.evidence(bundleID:browser).configured else {
            browserRepairDetail="已发现浏览器出口不同。请核对当前浏览器的独立代理或策略例外；不修改其他扩展的账号或配置。";return
        }
        browserRepairBundleID=browser;browserRepairAwaitingInstall=true
        do{try browserPolicyGuide.prepareAndOpen();browserRepairDetail="已为检测到的 WebRTC 绕行准备修复。请在 macOS 确认安装并重启浏览器，点击“检查设置并继续复测”；未完成的设置不会标为成功。"}
        catch{browserRepairDetail="浏览器修复准备失败："+error.localizedDescription}
    }

    var latestBrowserDiagnostic:DoctorReport? {BrowserDiagnosticPolicy.latestBrowserReport(doctorReports,profileID:selectedProfile?.id)}
    func prepareDiagnosticProtection() async -> Bool {
        guard !working,!guardBusy,!phase.isBusy else{return false}
        await refreshGuardState()
        if guardStatusReadable,guardStatus.phase=="protected",guardStatus.firewallLoaded,guardStatus.ipv6Blocked{return true}
        guard selectedProfile != nil else{navigateSetup(.configuration);errorMessage="请先选择线路，再启用防护并检查。";return false}
        if hasActiveSession || needsRecovery {guard await disconnect() else{return false}}
        fullProtection=true;save()
        await connect()
        guard guardStatusReadable,guardStatus.phase=="protected",guardStatus.firewallLoaded,guardStatus.ipv6Blocked else {
            if errorMessage==nil,!showProxyConflict{errorMessage="完整防护尚未建立，请完成系统授权或处理连接提示后重试。"}
            return false
        }
        return true
    }
    func prepareAndRunDeepCheck()async {
        guard !diagnosticActionsDisabled else{return}
        let start=Date()
        guard await prepareDiagnosticProtection() else{return}
        if let report=doctorReports.first(where:{$0.kind=="一分钟深度检查" && $0.startedAt>=start}) {showDoctorReport(report.id)}
        else {await deepSecurityCheck()}
    }
}

struct BrowserDiagnosticFollowup:View {
    @EnvironmentObject var model:AppModel
    @LocalState private var confirm=false
    var body:some View {
        if model.latestBrowserDiagnostic != nil || !model.browserCheckProgress.isEmpty || !model.browserRepairDetail.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                if let report=model.latestBrowserDiagnostic {
                    Text("浏览器："+DiagnosticResolution.headline(report))
                        .font(.headline)
                    Text("\(report.startedAt.formatted()) · 本次已结束。通过、设置问题与检测限制分别列出；更换连接后需重测。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !model.browserCheckProgress.isEmpty {
                    Text(model.browserCheckProgress).font(.callout).fixedSize(horizontal:false,vertical:true)
                        .accessibilityIdentifier("browser-check-progress")
                }
                if model.browserCheckCancel != nil {
                    Button("取消本次浏览器检查"){model.browserCheckCancel?()}
                }
                if !model.browserRepairDetail.isEmpty {
                    Text(model.browserRepairDetail).font(.callout).foregroundStyle(Style.accent).fixedSize(horizontal:false,vertical:true)
                        .accessibilityIdentifier("browser-repair-progress")
                }
                if model.browserRepairAwaitingInstall {
                    BrowserPolicyGuide(guide:model.browserPolicyGuide).disabled(model.diagnosticActionsDisabled)
                    HStack {
                        Button("检查设置并继续复测"){Task{await model.repairBrowserProtection(resuming:true)}}
                            .accessibilityIdentifier("browser-repair-resume")
                        Button("稍后处理"){model.browserRepairAwaitingInstall=false;model.browserRepairDetail="设置尚未完成，仍保留待处理状态。可随时点击“配置保护并复测”继续。"}
                    }.disabled(model.diagnosticActionsDisabled)
                } else {
                    HStack {
                        if let report=model.latestBrowserDiagnostic {Button("查看本次报告"){model.showDoctorReport(report.id)}}
                        Button("配置额外保护并复测"){confirm=true}.accessibilityIdentifier("browser-repair-start").disabled(model.diagnosticActionsDisabled)
                        Button("重新实测"){Task{await model.browserSecurityCheck()}}.disabled(model.diagnosticActionsDisabled)
                        Menu("选择浏览器并配置") {
                            ForEach(BrowserProtection.browsers.filter{NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0.bundleID) != nil},id:\.id){browser in
                                Button(browser.name){Task{await model.repairBrowserProtection(bundleID:browser.bundleID)}}
                            }
                        }.disabled(model.diagnosticActionsDisabled)
                    }
                }
            }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
            .background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            .confirmationDialog("配置浏览器保护并复测？",isPresented:$confirm,titleVisibility:.visible) {
                Button("开始处理"){Task{await model.repairBrowserProtection()}}
            } message:{Text("必要时建立全机防护并准备浏览器限制描述文件。安装需要你在 macOS 确认；会明确停在安装步骤，完成后继续复测。不会自动退出浏览器。")}
        }
    }
}
