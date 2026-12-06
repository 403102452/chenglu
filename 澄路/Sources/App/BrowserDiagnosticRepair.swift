import SwiftUI

@MainActor struct BrowserRepairEffects {
    var prepare:(AppModel)async->Bool
    var policy:(String?)->(supported:Bool,configured:Bool)
    var install:()throws->Void
    var test:(AppModel,String?)async->Void
    static func live(_ model:AppModel)->Self {
        .init(prepare:{await $0.prepareDiagnosticProtection()},policy:{(BrowserProtection.supports($0),BrowserProtection.evidence(bundleID:$0).configured)},install:{
            try model.browserPolicyGuide.prepareAndOpen()
        },test:{await $0.browserSecurityCheck(bundleID:$1,withinRepair:true)})
    }
}

extension AppModel {
    func repairBrowserProtection(resuming:Bool=false,bundleID:String?=nil,effects:BrowserRepairEffects?=nil)async {
        guard !diagnosticActionsDisabled else{return}
        let effects=effects ?? .live(self)
        diagnosticRepairBusy=true;defer{diagnosticRepairBusy=false}
        browserRepairDetail="1/3 正在核对全机防护与浏览器设置…";errorMessage=nil
        navigateSetup(.checks)
        guard await effects.prepare(self) else {
            browserRepairDetail="处理暂停："+(errorMessage ?? "请完成客户端激活、管理员授权或网络冲突处理，再重试。")
            return
        }
        if !resuming {browserRepairBundleID=bundleID ?? lastDiagnosticBrowserBundleID ?? BrowserProtection.defaultBundleID()}
        let browser=browserRepairBundleID,policy=effects.policy(browser)
        if policy.supported && !policy.configured {
            browserRepairAwaitingInstall=true
            if resuming {
                browserRepairDetail="2/3 还未读到生效的浏览器限制策略。请按下方步骤安装，完全退出并重开浏览器，再继续；当前没有标为通过。"
            }else{
                do{try effects.install();browserRepairDetail="2/3 安装文件已准备并打开。等待你在 macOS 安装并重启浏览器；此步骤尚未完成。"}
                catch{browserRepairDetail="2/3 安装文件未打开："+error.localizedDescription}
            }
            return
        }
        browserRepairAwaitingInstall=false
        browserRepairDetail="3/3 设置已核对，正在启动浏览器实测并等待回传…"
        let since=Date()
        await effects.test(self,browser)
        guard let report=latestBrowserDiagnostic,report.startedAt>=since else {
            browserRepairDetail="复测没有生成新报告，未使用旧结果冒充完成。请点击“重新实测”重试。";return
        }
        browserRepairDetail=DiagnosticResolution.summary(report)
        if !policy.supported {browserRepairDetail += " 本次浏览器不支持此限制描述文件；需要配置保护时，请从“选择浏览器并配置”选已安装的受支持浏览器。"}
        else if report.items.contains(where:{$0.id=="L6" && $0.verdict == .fail}) {browserRepairDetail += " 仍检测到不同出口，请核对浏览器扩展、独立代理或企业策略例外，并按本项步骤继续处理。"}
    }
}
