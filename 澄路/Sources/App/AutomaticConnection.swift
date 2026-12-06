import SwiftUI
import AppKit

extension AppModel {
    var connectionModeTitle:String {fullProtection ? "全机 TUN 防护" : preferences.systemProxy ? "自动系统代理" : "仅本地代理"}
    func chooseConnectionPorts()throws {
        let pair=try PortCheck.availablePair(mixed:preferences.mixedPort,controller:preferences.controllerPort)
        if pair.0 != preferences.mixedPort || pair.1 != preferences.controllerPort {
            preferences.mixedPort=pair.0;preferences.controllerPort=pair.1;save()
            log("已自动避让占用端口","代理与控制端口已重新分配，未结束其他应用。")
        }
    }
    func reviewConnectionConflicts()async->Bool {
        await refreshGuardState()
        if !guardStatusReadable {await refreshLocalConflicts()}
        let checked=guardStatusReadable ? displayNetworkConflicts : localNetworkConflicts
        guard checked != nil else{errorMessage="网络冲突检查暂未完成，请稍后重试。";return false}
        let conflicts=checked ?? []
        guard !conflicts.isEmpty || SystemProxy.hasOther(port:preferences.mixedPort) else{return true}
        proxyConflictDetail=conflicts.isEmpty ? "系统当前存在其他代理或自动代理配置。请确认其所属应用后退出，澄路会保留恢复备份。" : conflicts.joined(separator:"；")
        // Capture exact process identities. Never kill a process just because
        // it owns a desired port, and never target generic node/terminal apps.
        conflictingApps=NSWorkspace.shared.runningApplications.filter { app in
            guard app.processIdentifier != getpid(),let url=app.bundleURL else{return false}
            let name=url.lastPathComponent.lowercased()
            return ["cc-hahaeasy.app","clash verge.app","clashx.app","surge.app","stash.app","v2rayu.app"].contains(name)
        }
        showProxyConflict=true;return false
    }
    func resolveProxyConflicts(force:Bool)async {
        guard !resolvingProxyConflict else{return};resolvingProxyConflict=true;defer{resolvingProxyConflict=false}
        let reviewed=conflictingApps
        for target in reviewed where !target.isTerminated {
            guard let current=NSRunningApplication(processIdentifier:target.processIdentifier),current.bundleURL==target.bundleURL,current.launchDate==target.launchDate else{continue}
            if force{_ = current.forceTerminate()}else{_ = current.terminate()}
        }
        for _ in 0..<30 {
            if reviewed.allSatisfy(\.isTerminated){break}
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        await refreshGuardState()
        guard guardStatusReadable,(displayNetworkConflicts ?? []).isEmpty,!SystemProxy.hasOther(port:preferences.mixedPort) else {
            proxyConflictDetail="退出后仍检测到："+(displayNetworkConflicts ?? []).joined(separator:"；")+"。后台 VPN 隧道可能独立运行；请在对应应用中断开。不会强杀未知系统服务。"
            conflictExitAttempted=true;return
        }
        showProxyConflict=false;conflictExitAttempted=false
        await reconnectAfterConflictReview()
    }
    func reconnectAfterConflictReview() async {
        await refreshGuardState()
        guard displayNetworkConflicts?.isEmpty == true else {_ = await reviewConnectionConflicts();return}
        // Resume an existing guard session without restoring ordinary networking.
        if systemProtectionActive {
            if guardStatus.phase=="blocked" {await guardAction("resume")}
            else if guardStatus.phase != "protected" {errorMessage="请先完成当前防护状态切换。"}
        } else if hasActiveSession {
            errorMessage="请先恢复旧版代理，再连接全机独占防护。"
        } else {await connect()}
    }
    func automaticConnectionChecks()async {
        guard phase.isConnected,!diagnosticRepairBusy,!screeningBrowserBusy else{return}
        let started=Date()
        await synchronizeExitTimezone()
        guard preferences.automaticChecks ?? true,phase.isConnected else{return}
        let profile=selectedProfile?.id,line=selectedNode
        if fullProtection {await resolveDiagnostics();await refreshPreparation();return}else{await diagnose()}
        guard phase.isConnected,profile==selectedProfile?.id,line==selectedNode else{return}
        await browserSecurityCheck(automatic:true)
        if systemProtectionConnected,phase.isConnected,automaticDeepCheckStarted {
            automaticDeepCheckStarted=false;await deepSecurityCheck(alreadyStarted:true)
        }
        if systemProtectionConnected,phase.isConnected,profile==selectedProfile?.id,line==selectedNode {
            saveDiagnosticSummary(since:started)
        }
        await refreshPreparation()
    }
}

struct ProxyConflictView:View {
    @EnvironmentObject var model:AppModel
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("处理网络冲突").font(.title2.bold())
            Text("澄路将自动配置当前固定线路。只允许澄路接管网络；其他 VPN / 代理需要先退出或断开。端口占用单独处理，不会据此结束未知进程。")
            Text("无法识别所属应用的后台进程，请到原客户端断开；系统 VPN 可在系统设置中处理。").font(.callout)
            Button("打开系统网络设置") {NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.Network-Settings.extension")!)}
            Text(model.proxyConflictDetail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            ForEach(model.conflictingApps,id:\.processIdentifier){app in
                HStack {Text(app.localizedName ?? "网络客户端");Spacer();Button("打开应用"){app.activate(options:[.activateIgnoringOtherApps])}}
            }
            if model.conflictExitAttempted {Text("强制退出可能丢失所选代理应用未保存的设置；独立后台隧道仍需正常断开。").foregroundStyle(.orange)}
            HStack {
                Button("暂不处理"){model.showProxyConflict=false}
                Spacer()
                if model.conflictExitAttempted,!model.conflictingApps.isEmpty {
                    Button("授权强制退出所列应用"){Task{await model.resolveProxyConflicts(force:true)}}
                }
                Button(model.conflictingApps.isEmpty ? "重新检查并连接" : "授权退出所列应用并连接") {
                    Task{if model.conflictingApps.isEmpty{model.showProxyConflict=false;await model.reconnectAfterConflictReview()}else{await model.resolveProxyConflicts(force:false)}}
                }.buttonStyle(.borderedProminent)
            }.disabled(model.resolvingProxyConflict)
        }.padding(26).frame(width:580)
    }
}
