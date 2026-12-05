import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate:NSObject,NSApplicationDelegate,UNUserNotificationCenterDelegate {
    static weak var model:AppModel?
    static var updateExitAuthorized=false
    static var quitExitAuthorized=false
    static func showMain(){NSApp.setActivationPolicy(.regular);NSApp.activate(ignoringOtherApps:true);NSApp.windows.first(where:{$0.canBecomeMain})?.makeKeyAndOrderFront(nil)}
    static func hideMain(){NSApp.windows.filter{$0.canBecomeMain}.forEach{$0.orderOut(nil)};NSApp.setActivationPolicy(.accessory)}
    static var pendingNotificationSection:String?
    func applicationDidFinishLaunching(_ notification:Notification){UNUserNotificationCenter.current().delegate=self}
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,withCompletionHandler completionHandler:@escaping(UNNotificationPresentationOptions)->Void){completionHandler([.banner,.sound])}
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse,withCompletionHandler completionHandler:@escaping()->Void){
        let section=response.notification.request.content.userInfo["section"] as? String
        Task{@MainActor in
            if response.actionIdentifier==UNNotificationDefaultActionIdentifier {
                if let section=BusinessNotificationDestination.section(section){if let model=Self.model{model.businessSection=section;model.businessNavigationID=UUID()}else{Self.pendingNotificationSection=section}}
                Self.showMain()
            }
            completionHandler()
        }
    }

    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if Self.updateExitAuthorized || Self.quitExitAuthorized{return .terminateNow}
        guard let model=Self.model else{return .terminateNow}
        if ApplicationExitPolicy.preserveTray(protected:model.systemProtectionActive,quitAuthorized:Self.quitExitAuthorized,updateAuthorized:Self.updateExitAuthorized){Self.hideMain();return .terminateCancel}
        if model.phase.isBusy || model.working || model.importBusy || model.guardBusy {model.errorMessage="请等当前操作完成后再退出。";return .terminateCancel}
        if model.hasActiveSession {
            Task{let result=await model.disconnect();sender.reply(toApplicationShouldTerminate:result)}
            return .terminateLater
        }
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {false}
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows:Bool)->Bool {
        Self.showMain()
        return true
    }
}

@main
struct ChengluApp:App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model=AppModel()
    private var recovery:Bool {Bundle.main.object(forInfoDictionaryKey:"ChengluRecovery") as? Bool == true}
    private var uninstaller:Bool {Bundle.main.object(forInfoDictionaryKey:"ChengluUninstaller") as? Bool == true}
    private var title:String {uninstaller ? "澄路卸载" : recovery ? "澄路网络恢复" : (Bundle.main.object(forInfoDictionaryKey:"ChengluValidation") as? Bool == true ? "澄路验证" : "澄路")}
    var body:some Scene {
        Window(title,id:"main") {
            Group {if uninstaller {UninstallView()}else if recovery {RecoveryView()}else{ClientRootView()}}
                .environmentObject(model)
                .preferredColorScheme(model.preferences.appearance == "dark" ? .dark : model.preferences.appearance == "light" ? .light : nil)
                .onAppear{if !uninstaller{AppDelegate.model=model;if let section=AppDelegate.pendingNotificationSection{model.businessSection=section;model.businessNavigationID=UUID();AppDelegate.pendingNotificationSection=nil};AppUpdater.shared.windowReady(model:model);BusinessNotifications.shared.start(model:model)}}
        }.defaultSize(width:1120,height:780)
        .commands{CommandGroup(replacing:.newItem){};CommandGroup(after:.appInfo){Button("打开数据目录"){NSWorkspace.shared.open(Paths.root)}}}
        MenuBarExtra(isInserted:.constant(!uninstaller)) {
            TrayView().environmentObject(model)
        } label: {
            HStack(spacing:4) {
                Image(systemName:model.trayStatus.showsTraffic ? "point.3.connected.trianglepath.dotted" : "network")
                if (model.preferences.menuBarShowsSpeed ?? true) && model.trayStatus.showsTraffic {
                    Text("↓ \(Formatters.rate(model.downloadRate)) ↑ \(Formatters.rate(model.uploadRate))").monospacedDigit()
                }
            }.accessibilityLabel(title + " · " + model.trayStatus.title)
        }
    }
}

struct TrayView:View {
    @EnvironmentObject var model:AppModel
    @ObservedObject private var business=BusinessRuntime.shared
    @ObservedObject private var notices=BusinessNotifications.shared
    @Environment(\.openWindow) var openWindow
    var body:some View {
        Text(model.trayStatus.title)
        if model.guardStatusReadable && model.guardStatus.owner==getuid() && !model.guardStatus.label.isEmpty {
            Text("出口：" + model.guardStatus.label)
            if let ip=model.guardStatus.exitIPv4 {Text("上次确认 IPv4：" + ip)}
        }
        if model.trayStatus.showsTraffic {
            Text("↓ \(Formatters.rate(model.downloadRate))  ↑ \(Formatters.rate(model.uploadRate))")
        }
        if model.trayStatus.canResume,model.guardStatus.phase=="paused",let until=model.guardStatus.pauseUntil {
            Text("恢复时间：" + until.formatted(date:.omitted,time:.shortened))
        }
        Menu("选择当前出口内的线路") {
            Button(model.selectedNode==ConfigFactory.automatic ? "✓ 自动优选" : "自动优选") {selectLine(ConfigFactory.automatic)}
            ForEach(model.nodes) {node in
                Button((model.selectedNode==node.name ? "✓ " : "") + node.name) {selectLine(node.name)}
            }
        }.disabled(!model.trayStatus.canSelectLine || model.nodes.isEmpty)
        Menu("暂停防护") {
            ForEach([10,30,60],id:\.self) {minutes in
                Button("\(minutes) 分钟…") {guard model.trayStatus.canPause else{return};showMain();model.requestedPauseMinutes=minutes}
            }
        }.disabled(!model.trayStatus.canPause)
        Button("恢复完整防护 / 重试当前出口") {
            guard model.trayStatus.canResume else{return}
            Task{await model.guardAction("resume");if model.errorMessage != nil{showMain()}}
        }.disabled(!model.trayStatus.canResume)
        if model.preactivationActive {
            Button(model.connectionActionTitle){Task{await model.connect();if model.errorMessage != nil || model.requestedScreeningProfile != nil{showMain()}}}.disabled(!model.canRequestConnection)
        }
        if model.trayStatus.canStop {
            Button("断开并恢复网络"){showMain();model.networkRiskAction = .disconnect}
        }else{Button(model.connectionActionTitle){Task{await model.connect();if model.errorMessage != nil || model.requestedScreeningProfile != nil{showMain()}}}.disabled(!model.canRequestConnection)}
        Divider()
        Toggle("菜单栏显示实时网速",isOn:Binding(get:{model.preferences.menuBarShowsSpeed ?? true},set:{model.preferences.menuBarShowsSpeed=$0;model.save();if model.errorMessage != nil{showMain()}}))
        Button(notices.unreadMessages.map{"绑定账户消息（\($0) 条未读）"} ?? "消息（未读数待同步）") {
            model.businessSection="messages";model.businessNavigationID=UUID();showMain();Task{await notices.check()}
        }
        Text("未读数属于本机绑定账户，每30秒同步")
        Button("打开澄路"){showMain()}
        Button(model.guardStatus.installed || business.ready || business.supervised ? "关闭界面（后台继续运行）" : "退出澄路"){if model.guardStatus.installed || business.ready || business.supervised {AppDelegate.hideMain()}else{NSApp.terminate(nil)}}
        if model.guardStatus.installed || business.ready || business.supervised {Button("彻底退出并恢复网络"){showMain();model.networkRiskAction = .quit}}
    }
    private func showMain(){NSApp.setActivationPolicy(.regular);openWindow(id:"main");AppDelegate.showMain()}
    private func selectLine(_ name:String){
        guard model.trayStatus.canSelectLine else{return}
        Task{await model.selectNode(name);if model.errorMessage != nil{showMain()}}
    }
}

struct RecoveryView:View {
    @EnvironmentObject var model:AppModel
    @LocalState private var started=false
    var body:some View {
        VStack(spacing:22){Image(systemName:"arrow.counterclockwise.circle").font(.system(size:56,weight:.ultraLight)).foregroundStyle(Style.accent);Text("把网络设置恢复回来").font(.system(size:25,weight:.semibold));Text("恢复澄路接管前的 DNS、代理和时区，撤回澄路的防火墙规则并停止内核。其他软件后续修改的设置会保留。恢复后恢复普通联网，真实出口 IP 可见。").font(.system(size:13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth:400);if model.working{ProgressView()}else if started && !model.needsRecovery && model.errorMessage == nil{Label("恢复已完成",systemImage:"checkmark.circle.fill").foregroundStyle(Style.accent)};if let error=model.errorMessage{Text(error).font(.system(size:12)).foregroundStyle(.red)};Button("恢复网络"){started=true;model.errorMessage=nil;Task{await model.emergencyRecover()}}.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.working);Text("macOS 会要求管理员授权。").font(.system(size:11)).foregroundStyle(.secondary)}.padding(48).frame(width:560,height:430).tint(Style.accent)
    }
}
