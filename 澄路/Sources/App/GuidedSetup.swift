import SwiftUI

extension AppModel {
    func navigateSetup(_ destination:SetupDestination) {
        setupDestination=destination;setupNavigationID=UUID()
    }
    func prepareAutomatically(firstLaunch:Bool=false) async {
        guard !diagnosticRepairBusy,!setupBusy,!preparingConnection,!working,!phase.isBusy,!guardBusy,!screeningBusy,!importBusy else{return}
        if firstLaunch {guard !startupPreparationAttempted else{return};startupPreparationAttempted=true}
        setupBusy=true;setupDetail="正在检查本机环境、可用端口和后台状态…"
        defer{setupBusy=false}
        // Respect saved choices; preparation never changes the selected line,
        // current proxy, connection mode, default browser or system clock.
        if preferences.automaticChecks == nil {preferences.automaticChecks=true;save()}
        if !hasActiveSession {
            do{try chooseConnectionPorts()}catch{setupDetail="端口准备未完成："+friendly(error);return}
        }
        await BusinessRuntime.shared.refresh()
        await refreshPreparation()
        if phase.isConnected,preferences.automaticChecks ?? true {await automaticConnectionChecks()}else{await diagnose()}
        setupDetail=phase.isConnected ? "已检查当前固定线路。查看下方具体结果；需要系统授权或独立实测的项目可直接处理。" : "基础检查已完成。导入订阅后点击连接，自动配置所选模式并检查；可选项不阻止连接。"
    }
    func performSetupAction(_ action:SetupAction) async {
        guard !diagnosticRepairBusy,!setupBusy,!preparingConnection,!working,!phase.isBusy,!guardBusy,!screeningBusy else{return}
        switch action {
        case .check:await prepareAutomatically()
        case .connect:
            if phase.isConnected {await diagnose()}
            else if selectedProfile == nil {navigateSetup(.configuration)}
            else {navigateSetup(.connection);await connect()}
        case .conflicts:_ = await reviewConnectionConflicts()
        case .browserTest:await browserSecurityCheck()
        case .browserRepair:await repairBrowserProtection()
        case .browserSettings:navigateSetup(.browser)
        case .browserInstall:
            await repairBrowserProtection()
        case .diagnosticRepair:await resolveDiagnostics()
        case .timeSettings:navigateSetup(.time)
        case .backend:navigateSetup(.backend)
        case .configuration:navigateSetup(.configuration)
        case .lines:navigateSetup(.lines)
        case .protection:navigateSetup(.protection)
        case .authorization:navigateSetup(.authorization)
        case .help:navigateSetup(.help)
        }
    }
}
