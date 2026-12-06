import SwiftUI
import AppKit

@MainActor
struct ScreeningBrowserEffects {
    var refresh:(AppModel)async throws->Void
    var open:(URL)->Bool
    static var live:Self {.init(refresh:{try await $0.refreshScreeningState()},open:{NSWorkspace.shared.open($0)})}
}

extension AppModel {
    func automaticallyCheckImportedProfile(_ profile:Profile,run:((AppModel,Profile)async->Void)?=nil)async {
        screeningProfileID=profile.id
        if let run{await run(self,profile);return}
        scanProfile(profile,target:.claude,diagnosticOnly:true)
        if let task=screeningTask{await task.value}
        if let failure=screeningFailure{log("配置已保存，自动体检未完成",failure)}
    }
    var screeningActionsBusy:Bool {screeningPreparing || screeningBrowserBusy || screeningBusy || importBusy || guardBusy || phase.isBusy || diagnosticRepairBusy || preparingConnection || setupBusy || working || lineSwitchBusy}
    func screeningBrowserFile(_ profile:UUID)->URL {Paths.root.appendingPathComponent("node-screening/\(profile.uuidString)-browser.json")}

    /// Called only after the sheet explains the temporary interruption.
    func prepareScreening(_ profile:Profile,target:ScreeningTarget)async {
        guard !screeningActionsBusy else{return}
        screeningPreparing=true;screeningFailure=nil;errorMessage=nil
        screeningProgress="正在暂停当前连接并准备检测…"
        if phase.isConnected || (systemProtectionActive && !preactivationActive && guardStatus.phase != "blocked") {
            screeningReturnProfileID=selectedProfile?.id;screeningReturnLine=selectedNode
            if systemProtectionActive {
                await guardAction("block")
                guard errorMessage==nil,guardStatusReadable,guardStatus.phase=="blocked",guardStatus.firewallLoaded,guardStatus.ipv6Blocked else {
                    screeningFailure=errorMessage ?? "尚未确认公网阻断，检测未启动。请重试。";screeningPreparing=false;return
                }
            }else if !(await disconnect()) {screeningFailure=errorMessage ?? "断开未完成，请重试。";screeningPreparing=false;return}
        }
        screeningPreparing=false
        scanProfile(profile,target:target,diagnosticOnly:true)
    }
    func reconnectAfterScreening()async {
        guard !screeningActionsBusy,let id=screeningReturnProfileID,profiles.contains(where:{$0.id==id}) else{return}
        if let line=screeningReturnLine,let index=profiles.firstIndex(where:{$0.id==id}){profiles[index].selectedLine=line}
        preferences.selectedProfileID=id;save();errorMessage=nil;screeningProgress="正在恢复检测前的连接…"
        await connect()
        if phase.isConnected {screeningReturnProfileID=nil;screeningProgress="已恢复检测前的配置连接。"}
        else{screeningFailure=errorMessage ?? "连接尚未建立，请检查授权或网络冲突提示。"}
    }
    func browserCheck(_ row:NodeScreeningResult,report:NodeScreeningReport)->ScreeningBrowserCheck? {
        guard let profile=profiles.first(where:{$0.id==report.profileID}),screeningReportCurrent(profile) else{return nil}
        return screeningBrowserChecks.last{$0.matches(report,row:row)}
    }
    func browserReady(_ row:NodeScreeningResult,report:NodeScreeningReport)->Bool {
        guard let profile=profiles.first(where:{$0.id==report.profileID}),let source=try? Data(contentsOf:Paths.profiles.appendingPathComponent(profile.fileName)),
              row.ipv4.flatMap({reputationReceipt(report,ip:$0)})?.verdict != "excluded" else{return false}
        return ScreeningBrowserPolicy.ready(report:report,row:row,source:source,profileID:selectedProfile?.id,line:selectedNode,status:guardStatus,readable:guardStatusReadable,owner:getuid())
    }
    func openScreeningBrowser(_ row:NodeScreeningResult,report:NodeScreeningReport,connectIfNeeded:Bool=false,effects:ScreeningBrowserEffects?=nil)async {
        guard !screeningActionsBusy else{return}
        let effects=effects ?? .live
        screeningBrowserBusy=true;screeningFailure=nil;screeningBrowserVisit=nil;errorMessage=nil
        defer{screeningBrowserBusy=false}
        do {
            guard let profile=profiles.first(where:{$0.id==report.profileID}),screeningReport?.id==report.id,screeningReportCurrent(profile),row.transportAvailable,ScreeningTarget.supported.contains(report.target) else{throw ChengluError.message("报告已过期或订阅已变化，请先重新检测。")}
            if let ip=row.ipv4,reputationReceipt(report,ip:ip)?.verdict=="excluded" {throw ChengluError.message("此出口存在已确认的信誉风险，请更换线路。")}
            try await effects.refresh(self)
            if !browserReady(row,report:report) {
                guard connectIfNeeded else{throw ChengluError.message("当前连接与报告线路或出口不一致。请点击“连接此线路并验证”。")}
                // Resolve by full node identity before changing anything, never by a display name alone.
                let (provider,_)=try await connectionProvider(profile)
                let nodes=try NodeScreeningPolicy.rawNodes(provider)
                guard let node=try nodes.first(where:{try NodeScreeningPolicy.identity($0)==row.id}),let name=node["name"] as? String,
                      nodes.filter({$0["name"] as? String==name}).count==1 else{throw ChengluError.message("此线路已改变或不再允许连接，请重新检测。")}
                guard !needsRecovery else{throw ChengluError.message("请先恢复旧版系统代理，再使用全机防护连接此线路。")}
                screeningProgress="正在连接报告中的固定线路，随后打开 \(report.target.title)…"
                if systemProtectionActive && !preactivationActive && guardStatus.phase != "blocked" {
                    await guardAction("block")
                    guard errorMessage==nil,guardStatusReadable,guardStatus.phase=="blocked",guardStatus.firewallLoaded,guardStatus.ipv6Blocked else{throw ChengluError.message(errorMessage ?? "尚未确认阻断，未切换线路。")}
                }else if phase.isConnected {guard await disconnect() else{throw ChengluError.message(errorMessage ?? "旧连接未断开。")}}
                guard let index=profiles.firstIndex(where:{$0.id==profile.id}) else{throw ChengluError.message("配置已移除。")}
                profiles[index].selectedLine="节点 / "+name;preferences.selectedProfileID=profile.id;save()
                await connect()
                try await effects.refresh(self)
            }
            guard screeningReport?.id==report.id,browserReady(row,report:report) else{throw ChengluError.message(errorMessage ?? "尚未确认同一线路和出口。请等待连接稳定后重试；本次没有记录验证结果。")}
            guard let url=URL(string:report.target.url),effects.open(url) else{throw ChengluError.message("浏览器未能打开。请设置默认浏览器后重试。")}
            screeningBrowserVisit=ScreeningBrowserVisit(reportID:report.id,rowID:row.id,generation:guardStatus.generation,openedAt:Date())
            screeningProgress="已打开 \(report.target.title)。请在浏览器完成页面验证或登录，能正常进入后返回这里确认；仅打开网页不算通过。"
        }catch{screeningFailure=error.localizedDescription}
    }
    func confirmScreeningBrowser(_ row:NodeScreeningResult,report:NodeScreeningReport,accessible:Bool,effects:ScreeningBrowserEffects?=nil)async {
        guard !screeningActionsBusy else{return}
        let effects=effects ?? .live
        screeningBrowserBusy=true;defer{screeningBrowserBusy=false}
        do{try await effects.refresh(self)}catch{screeningBrowserVisit=nil;screeningFailure=error.localizedDescription;return}
        guard let visit=screeningBrowserVisit,screeningReport?.id==report.id,browserReady(row,report:report),ScreeningBrowserPolicy.canConfirm(visit,report:report,row:row,generation:guardStatus.generation),let ip=row.ipv4 else {
            screeningBrowserVisit=nil;screeningFailure="验证期间线路、出口或报告已改变，或超过 15 分钟。请重新打开官网验证。";return
        }
        let check=ScreeningBrowserCheck(reportID:report.id,rowID:row.id,target:report.target,ipv4:ip,confirmedAt:Date(),accessible:accessible)
        var updated=screeningBrowserChecks.filter{$0.reportID==report.id && $0.rowID != row.id};updated.append(check)
        do {
            try PrivateFiles.write(JSONEncoder().encode(updated),to:screeningBrowserFile(report.profileID));screeningBrowserChecks=updated;screeningBrowserVisit=nil;screeningFailure=nil
            screeningProgress=accessible ? "已记录：浏览器正常访问（用户确认）。自动请求与签名信誉保留独立结论。" : "已记录：浏览器仍无法访问。请按官网提示完成验证或检查账号；若持续拒绝访问，可联系站点支持或稍后重试。"
        }catch{screeningFailure="保存验证结果失败，请重试。"}
    }
}
