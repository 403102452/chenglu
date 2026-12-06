import SwiftUI
import AppKit

@MainActor struct BrowserDiagnosticEffects {
    var capture:(String?,Bool)async throws->[String:Any]
    var refresh:(AppModel)async->Void
    var policy:(String?)->(supported:Bool,configured:Bool,detail:String)
    var facts:()async->[String:Any]?={nil}
    static func live(_ model:AppModel)->Self {
        .init(capture:{bundleID,automatic in
            // A single click in the client starts the page; no second hidden start step.
            let check=try BrowserLoopbackCheck(timeout:automatic ? 25 : 45,automatic:true,origin:model.diagnosticRepairBusy ? .repair : automatic ? .automatic : .standalone)
            model.browserCheckCancel={check.cancel()};model.browserCheckProgress="浏览器检测已启动，正在采集并等待回传。请保持页面开启；可取消本次检查。";defer{check.cancel();model.browserCheckCancel=nil}
            if let bundleID {
                guard BrowserProtection.browsers.contains(where:{$0.bundleID==bundleID}) || bundleID=="com.apple.Safari",let application=NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundleID) else{throw ChengluError.message("未找到所选浏览器，请在“指定浏览器”中选择已安装的浏览器。")}
                _ = try await NSWorkspace.shared.open([check.url],withApplicationAt:application,configuration:NSWorkspace.OpenConfiguration())
            }else{guard NSWorkspace.shared.open(check.url) else{throw ChengluError.message("无法打开默认浏览器，请选择指定浏览器后重试。")}}
            return try await check.result()
        },refresh:{await $0.refreshGuardState()},policy:{id in
            let value=BrowserProtection.evidence(bundleID:id)
            return (BrowserProtection.supports(id),value.configured,value.detail)
        },facts:{try? await ProtectionBridge.request(["action":"doctor"])})
    }
}

extension AppModel {
    func publishDiagnosticReport(_ report:DoctorReport) {
        let previous=doctorReports.first{$0.id==currentReportID}
        doctorReports.insert(report,at:0)
        if let previous,previous.kind=="处理与复检汇总",previous.profileID==report.profileID,previous.guardGeneration==report.guardGeneration,report.profileID != nil,report.guardGeneration != nil,(0...900).contains(Date().timeIntervalSince(previous.startedAt)) {
            var updated=DiagnosticResolution.applying(report,to:previous);updated.id="CK-"+UUID().uuidString;updated.completedAt=Date()
            doctorReports.insert(updated,at:0);diagnostics=updated.networkItems;currentReportID=updated.id
        }else{diagnostics=report.networkItems;currentReportID=report.id}
        doctorReports=Array(doctorReports.prefix(100))
        do{try PrivateFiles.write(JSONEncoder().encode(doctorReports),to:Paths.root.appendingPathComponent("doctor-reports.json"))}
        catch{errorMessage="本次结果已显示，但历史保存失败。请导出报告。"}
    }
    func browserSecurityCheck(bundleID:String?=nil,automatic:Bool=false,withinRepair:Bool=false,effects:BrowserDiagnosticEffects?=nil) async {
        guard !diagnosticRepairBusy || withinRepair else{return}
        guard !working,!screeningBusy,!screeningPreparing,!screeningBrowserBusy else{return}
        working=true;activeDiagnostic = .browser;errorMessage=nil;browserCheckProgress="正在打开浏览器并自动检测，通常约 10 秒；请保留检测页，最多等待 45 秒。"
        defer{working=false;activeDiagnostic=nil;browserCheckCancel=nil}
        let effects=effects ?? .live(self),started=Date(),initialProfile=selectedProfile?.id,initialSession=generation
        let initialExit=systemProtectionActive ? (guardStatus.exitIPv4 ?? "") : exitIP,initialGeneration=guardStatus.generation,initialPhase=guardStatus.phase,initialLine=selectedNode
        let reportGeneration=fullProtection ? initialGeneration : initialSession.uuidString
        let selectedBrowser=bundleID ?? BrowserProtection.defaultBundleID();lastDiagnosticBrowserBundleID=selectedBrowser
        do {
            let result=try await effects.capture(selectedBrowser,automatic)
            let facts=await effects.facts()
            await effects.refresh(self)
            var report=DoctorReport();report.startedAt=started;report.kind="独立浏览器实测";report.engineVersion=engineVersion;report.profileID=initialProfile;report.guardGeneration=reportGeneration
            let ip=result["ipv4"] as? String ?? "",v6=result["ipv6"] as? String ?? "",candidates=result["candidates"] as? [String] ?? []
            let unchanged=phase.isConnected && initialProfile==selectedProfile?.id && initialSession==generation && initialLine==selectedNode && initialGeneration==guardStatus.generation && initialPhase==guardStatus.phase && initialExit==(systemProtectionActive ? (guardStatus.exitIPv4 ?? "") : exitIP) && NodeScreeningPolicy.publicIPv4(initialExit)
            report.items.append(Diagnostic(id:"L10",title:"浏览器结果回传",verdict:.pass,detail:"本次浏览器采集已结束，结果已收到。",group:"浏览器",method:"本机一次性会话回传",evidence:[result["userAgent"] as? String ?? "未知浏览器"],limitations:"回传成功不代表其他检查均通过。",execution:.measured))
            report.items.append(Diagnostic(id:"L5",title:"浏览器 IPv4 出口",verdict:!unchanged || ip.isEmpty ? .unknown : ip==initialExit ? .pass : .fail,detail:!unchanged ? "连接已改变或缺少固定出口，请稳定连接后重试。" : ip.isEmpty ? "浏览器未能取得 IPv4 检测响应。请确认检测页可以联网，并选择指定浏览器重试。" : "浏览器出口："+ip,group:"浏览器",method:"当前浏览器访问 ipify IPv4 端点",limitations:"仅代表本次 HTTP 请求。",execution:!unchanged || ip.isEmpty ? .blocked : .measured))
            let blocked=BrowserDiagnosticPolicy.ipv6Blocked(guardStatus,readable:guardStatusReadable,unchanged:unchanged)
            report.items.append(Diagnostic(id:"browser-ipv6-policy",title:"系统 IPv6 阻断设置",verdict:blocked ? .pass : .unknown,detail:blocked ? "当前连接的防护后台已确认 IPv6 阻断规则加载。" : "尚未取得当前连接的阻断凭据，请启用完整防护并复测。",group:"浏览器",method:"后台规则状态读回",limitations:"设置状态与外连实测分别记录。",execution:.measured))
            report.items.append(BrowserDiagnosticPolicy.webrtc(candidates,state:result["webrtcState"] as? String,expected:initialExit,unchanged:unchanged))
            let sameFacts=((facts?["status"] as? [String:Any])?["generation"] as? String)==initialGeneration
            report.items.append(BrowserDiagnosticPolicy.ipv6(v6,unchanged:unchanged,blocked:blocked,physicalIPv6Available:sameFacts ? facts?["physicalIPv6Available"] as? Bool:nil))
            let policy=effects.policy(selectedBrowser)
            report.items.append(Diagnostic(id:"P7",title:"浏览器额外限制设置（可选）",verdict:policy.supported && policy.configured ? .pass : report.items.contains(where:{$0.id=="L6" && $0.verdict == .fail}) && policy.supported ? .warning : .info,detail:policy.supported ? policy.detail+"。这是额外限制设置；未安装本身不代表当前出口泄漏。实际结果见 WebRTC 出口。" : "此浏览器不支持澄路提供的限制描述文件；其实际出口结果见上方。可选择已安装的 Chrome、Edge、Brave 或 Firefox 配置并实测。",group:"浏览器",method:"所选浏览器的强制策略读回",limitations:"策略读回不代替浏览器运行行为，也不保证所有网站均使用同一策略。",execution:.measured))
            report.items=report.items.map{var row=$0;if row.execution==nil{row.execution = .measured};return row};report.completedAt=Date()
            publishDiagnosticReport(report);browserCheckProgress=DiagnosticResolution.summary(report);log("浏览器检查已结束",browserCheckProgress)
        }catch {
            let message="本次检查未完成："+friendly(error)+" 请保持检测页开启、允许本机检测页运行脚本，再点击“重新实测”或选择其他浏览器。"
            publishDiagnosticReport(BrowserDiagnosticPolicy.failure(startedAt:started,profileID:initialProfile,generation:reportGeneration,reason:message))
            browserCheckProgress=message
            if !automatic{errorMessage=message};log("浏览器检查未完成",message)
        }
    }
}
