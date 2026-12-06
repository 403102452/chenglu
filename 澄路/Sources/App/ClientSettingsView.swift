import SwiftUI
import AppKit

struct ClientSettingsView:View {
    @EnvironmentObject var model:AppModel
    @Binding var selection:ClientSettingsSelection
    @LocalState private var timezone=TimeZone.current.identifier
    var body:some View {
        VStack(alignment:.leading,spacing:20){
            VStack(alignment:.leading,spacing:6){
                Text("设置").font(.system(size:24,weight:.semibold))
                Text("常用偏好自动保存；需要安装或修改系统设置时，会单独提示。").font(.callout).foregroundStyle(.secondary)
            }
            Picker("设置分类",selection:Binding(get:{selection.section},set:{selection = .init(section:$0)})){
                ForEach(ClientSettingsSection.allCases,id:\.self){Text($0.rawValue).tag($0)}
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:720).accessibilityIdentifier("settings-categories")
            switch selection.section {
            case .general:general
            case .browser:browser
            case .advanced:advanced
            case .about:about
            }
        }
    }
    private func card<Content:View>(_ title:String,@ViewBuilder content:()->Content)->some View {
        SurfaceCard(padding:20){VStack(alignment:.leading,spacing:14){Text(title).font(.headline);content()}.frame(maxWidth:.infinity,alignment:.leading)}
    }
    private var general:some View {
        VStack(alignment:.leading,spacing:16){
            card("使用偏好"){
                Picker("外观",selection:Binding(get:{model.preferences.appearance},set:{model.preferences.appearance=$0;model.save()})){
                    Text("跟随系统").tag("system");Text("浅色").tag("light");Text("深色").tag("dark")
                }.accessibilityIdentifier("settings-appearance")
                Toggle("登录 Mac 后打开澄路",isOn:Binding(get:{model.loginLaunchEnabled},set:{model.setLoginLaunch($0)}))
                Toggle("菜单栏显示网速",isOn:Binding(get:{model.preferences.menuBarShowsSpeed ?? true},set:{model.preferences.menuBarShowsSpeed=$0;model.save()}))
                Toggle("接收防护、工单与到期通知",isOn:Binding(get:{model.preferences.notifications},set:{enabled in Task{await model.setNotifications(enabled)}}))
                BusinessNotificationSettings()
            }
            card("连接偏好"){
                Toggle("连接后自动检查网络和浏览器",isOn:Binding(get:{model.preferences.automaticChecks ?? true},set:{model.preferences.automaticChecks=$0;model.save()}))
                    .accessibilityIdentifier("settings-auto-checks")
                Toggle("允许访问局域网设备",isOn:Binding(get:{model.preferences.allowLAN},set:{model.preferences.allowLAN=$0;model.save()}))
                    .disabled(model.hasActiveSession || model.phase.isConnected || model.phase.isBusy).accessibilityIdentifier("settings-lan")
                Text((model.hasActiveSession || model.phase.isConnected) ? "要更改打印机、路由器、NAS 的访问设置，请先断开连接。":"用于访问打印机、路由器和 NAS；下次连接时生效。")
                    .font(.callout).foregroundStyle(.secondary)
                Divider()
                Text("连接时自动启用全机防护；授权或网络冲突需要处理时，客户端会提示。").font(.callout).foregroundStyle(.secondary)
                if model.preactivationActive {
                    Label("连接前外网阻断已开启",systemImage:"lock.shield").foregroundStyle(.orange)
                    Button("管理外网阻断"){selection = .init(section:.advanced,group:.preactivation)}
                }
            }
        }
    }
    private var browser:some View {
        card("浏览器保护（可选）"){
            BrowserPolicyGuide(guide:model.browserPolicyGuide)
            Button("运行浏览器实测并查看报告"){Task{await model.browserSecurityCheck()}}
                .disabled(!model.phase.isConnected || model.diagnosticActionsDisabled).accessibilityIdentifier("settings-browser-test")
            if !model.phase.isConnected{Text("安装配置和检查设置无需连接；运行实测前，请先连接线路。").font(.callout).foregroundStyle(.secondary)}
        }
    }
    private func group<Content:View>(_ value:ClientSettingsGroup,_ detail:String,@ViewBuilder content:@escaping()->Content)->some View {
        SurfaceCard(padding:18){
            DisclosureGroup(isExpanded:Binding(get:{selection.group==value},set:{selection.group=$0 ? value:nil})){
                VStack(alignment:.leading,spacing:12){content()}.frame(maxWidth:.infinity,alignment:.leading).padding(.top,14)
            }label:{VStack(alignment:.leading,spacing:4){Text(value.rawValue).font(.headline);Text(detail).font(.callout).foregroundStyle(.secondary)}}
        }
    }
    private var advanced:some View {
        VStack(alignment:.leading,spacing:12){
            Text("以下设置用于特殊需求或故障处理，按需展开。").font(.callout).foregroundStyle(.secondary)
            group(.network,"端口、固定出口与局域网例外") {NetworkSettingsEditor().environmentObject(model)}
            group(.preactivation,"等待线路开通时，只保留局域网访问"){
                Toggle("连接前阻断外网",isOn:Binding(get:{model.preactivationActive},set:{enabled in Task{await model.setPreactivation(enabled)}}))
                    .disabled(model.guardBusy || model.working || model.phase.isBusy || (model.hasActiveSession && !model.preactivationActive))
                if !model.preactivationAuthorized{Button("前往后台授权"){selection.group = .services}}
                if !model.preactivationProgress.isEmpty{Text(model.preactivationProgress).font(.callout).textSelection(.enabled)}
                Text("开启后普通应用无法访问外网，关闭窗口仍保持阻断。关闭此开关会恢复普通网络。").font(.callout).foregroundStyle(.secondary)
            }
            group(.time,"出口时区同步与电脑时间校准"){
                Text("时区").font(.headline)
                Text(model.timezoneSyncDetail).font(.callout)
                Text("连接时自动同步一次出口时区。此处可手动调整，首次修改可能需要管理员授权。").font(.callout).foregroundStyle(.secondary)
                HStack{
                    Button("重新同步出口时区"){Task{await model.synchronizeExitTimezone(force:true)}}.disabled(!model.phase.isConnected || model.timezoneSyncBusy || model.guardBusy)
                    Button("恢复原时区"){Task{await model.restoreManualTimezone()}}.disabled(model.guardBusy || model.timezoneSyncBusy)
                }
                DisclosureGroup("手动指定时区"){
                    VStack(alignment:.leading,spacing:8){
                        TextField("时区标识",text:$timezone)
                        HStack{Button("应用"){Task{await model.setManualTimezone(timezone)}};Button("设为北京时间"){Task{await model.setManualTimezone("Asia/Shanghai")}}}
                    }.disabled(model.guardBusy || model.timezoneSyncBusy)
                }
                Divider();Text("电脑时间").font(.headline);ClockSettings().environmentObject(model)
            }
            group(.process,"仅在 Claude 无响应或需要退出后台进程时使用"){ProcessSettings().environmentObject(model)}
            group(.services,"服务状态、系统授权与后台维护"){
                Text("网络防护后台").font(.headline)
                Text("首次安装或更新后台时需要管理员授权。本版本授权后，连接、断开、暂停和检查复用授权。钥匙串用于读取已保存账号，辅助功能用于 Claude 桌面登录，两者由 macOS 分别管理。").font(.callout).foregroundStyle(.secondary)
                Button("准备或更新防护后台"){Task{await model.preparePreactivation()}}
                    .disabled(model.guardBusy || model.hasActiveSession || model.working || model.importBusy || model.screeningBusy)
                if !model.preactivationProgress.isEmpty{Text(model.preactivationProgress).font(.callout)}
                if model.hasActiveSession{Text("请先断开连接，再更新或卸载防护后台。").font(.callout).foregroundStyle(.secondary)}
                Button("卸载防护后台（保留账号和配置）"){Task{await model.uninstallGuard()}}.disabled(model.hasActiveSession || model.guardBusy || model.working)
                Divider();Text("账号与订单服务").font(.headline);BusinessServiceSettings().environmentObject(model)
            }
            group(.recovery,"清理残留代理、独立恢复工具与完整卸载"){
                Text("网络无法恢复时，可先使用窗口左下角“恢复网络”。以下工具用于进一步排障。").font(.callout).foregroundStyle(.secondary)
                HStack{
                    Button("清理残留系统代理"){Task{await model.cleanStaleProxy(undo:false)}}
                    Button("撤销清理（2 分钟内）"){Task{await model.cleanStaleProxy(undo:true)}}
                }.disabled(model.working || model.guardBusy || model.phase.isBusy)
                Text("仅清理已确认失效的本机代理；存在其他活动 VPN 或冲突进程时不会执行。").font(.callout).foregroundStyle(.secondary)
                Button("打开独立网络恢复工具"){NSWorkspace.shared.open(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("澄路网络恢复.app"))}
                Button("打开完整卸载工具",role:.destructive){
                    let config=NSWorkspace.OpenConfiguration();config.arguments=["--target",Bundle.main.bundleURL.path]
                    NSWorkspace.shared.openApplication(at:Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("澄路卸载.app"),configuration:config){_,error in if let error{Task{@MainActor in model.errorMessage=error.localizedDescription}}}
                }.disabled(model.working || model.guardBusy || model.phase.isBusy)
            }
        }
    }
    private var about:some View {
        VStack(alignment:.leading,spacing:16){
            card("关于澄路"){
                LabeledContent("版本",value:(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "开发版")+" · 构建 "+(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "未打包"))
                Label(model.clientActivated ? "客户端已激活":"客户端尚未激活",systemImage:"key")
                Text(model.activationDetail).font(.callout).foregroundStyle(.secondary)
                DisclosureGroup("诊断信息与开源许可"){
                    VStack(alignment:.leading,spacing:10){
                        Text("连接内核："+model.engineVersion).font(.caption).textSelection(.enabled)
                        Button("打开本机数据文件夹"){NSWorkspace.shared.open(Paths.root)}
                        Link("Mihomo 开源许可",destination:URL(string:"https://github.com/MetaCubeX/mihomo/tree/Meta")!)
                    }
                }
            }
            card("客户端更新"){UpdateSettings().environmentObject(model)}
        }
    }
}

extension AppModel {
    func saveNetworkSettings(_ draft:NetworkSettingsDraft)->String? {
        guard !hasActiveSession,!phase.isConnected,!phase.isBusy,!working,!guardBusy else{return "请先结束当前操作并断开连接，再保存网络参数。"}
        do{
            let value=try draft.validated()
            guardOptions.expectedExitIPv4=value.ip;guardOptions.exceptions=value.exceptions
            preferences.mixedPort=value.mixed;preferences.controllerPort=value.controller
            errorMessage=nil;save();return errorMessage
        }catch{return (error as? ChengluError)?.errorDescription ?? "网络参数无效，请检查后重试。"}
    }
}

struct NetworkSettingsEditor:View {
    @EnvironmentObject var model:AppModel
    @LocalState private var draft=NetworkSettingsDraft()
    @LocalState private var note=""
    @LocalState private var failed=false
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            Text("默认参数适用于日常使用。修改后需要保存，下次连接时生效；未保存的输入不会影响连接。").font(.callout).foregroundStyle(.secondary)
            TextField("预期出口 IPv4（留空自动检测）",text:$draft.expectedIP)
            TextField("私有局域网例外（例如 192.168.1.0/24）",text:$draft.exceptions)
            TextField("代理端口",text:$draft.mixedPort)
            TextField("控制端口",text:$draft.controllerPort)
            HStack{
                Button("保存网络参数"){
                    if let error=model.saveNetworkSettings(draft){failed=true;note=error}else{failed=false;note="网络参数已保存，下次连接时生效。"}
                }.accessibilityIdentifier("settings-save-network")
                Button("撤销未保存的输入"){reload()}
            }
            if !note.isEmpty{Text(note).font(.callout).foregroundStyle(failed ? Color.orange:Color.teal).fixedSize(horizontal:false,vertical:true)}
        }.disabled(model.hasActiveSession || model.phase.isConnected || model.phase.isBusy || model.working || model.guardBusy)
        .onAppear{reload()}
        if model.hasActiveSession || model.phase.isConnected{Text("当前已连接，请先断开再修改网络参数。").font(.callout).foregroundStyle(.secondary)}
    }
    private func reload(){draft=NetworkSettingsDraft(preferences:model.preferences,options:model.guardOptions);note="";failed=false}
}
