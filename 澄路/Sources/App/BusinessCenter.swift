import Foundation
import SwiftUI
import WebKit
import Darwin

@MainActor
final class BusinessRuntime:ObservableObject {
    static let shared=BusinessRuntime()
    @Published var ready=false
    @Published var detail="本机业务服务尚未启动"
    @Published var busy=false
    @Published var supervised=false
    @Published var autostart=false
    static let origin=URL(string:"http://127.0.0.1:19443")!
    var folder:URL{Paths.root.appendingPathComponent("business")}
    func request(_ path:String,token:String?=nil,body:[String:Any]?=nil)async throws->Data {
        try await BusinessHTTP.request(origin:Self.origin,path:path,token:token,body:body)
    }

    var websiteManaged:Bool {FileManager.default.fileExists(atPath:folder.appendingPathComponent("website-authority.json").path) || FileManager.default.fileExists(atPath:Bundle.main.resourceURL!.appendingPathComponent("Business/require-website-authority").path)}
    private func ours(_ data:Data)->Bool {
        if websiteManaged {guard let authority=try? WebsiteAuthority.read(folder),let health=try? JSONSerialization.jsonObject(with:data) as? [String:Any] else{return false};return health["mode"] as? String=="website-managed" && health["mode"] != nil && health["instanceId"] as? String==authority.instanceId}
        guard let health=try? JSONSerialization.jsonObject(with:data) as? [String:Any],health["mode"] as? String=="local-sandbox",let own=try? Data(contentsOf:folder.appendingPathComponent("secrets.json")),let secrets=try? JSONSerialization.jsonObject(with:own) as? [String:Any],let instance=secrets["instanceId"] as? String else{return false}
        return health["instanceId"] as? String==instance
    }
    private var agent:BusinessAgent {
        BusinessAgent(plan:BusinessAgentPlan(node:Bundle.main.resourceURL!.appendingPathComponent("node"),folder:folder,userHome:FileManager.default.homeDirectoryForCurrentUser,port:19443))
    }
    func refresh()async {
        guard !busy else{return}
        autostart=agent.persistent;supervised=(try? await agent.registered())==true
        if let data=try? await request("/health"),ours(data){ready=true;detail=supervised ? "本机业务后台已连接，由系统维护运行" : "已有本机服务，可在空闲时重启并交由系统维护"}
        else{ready=false;detail=supervised ? "业务后台已登记，正在等待健康响应" : "本机业务后台未运行"}
    }
    func start()async {
        guard !UpdateLaunch.needsStartupHold() else{ready=false;detail="客户端更新尚未完成启动确认，业务后台暂不启动。";return}
        guard !busy else{return};busy=true;defer{busy=false}
        var started=false
        do {
            if websiteManaged {do{_ = try WebsiteAuthority.read(folder)}catch{throw ChengluError.message("官网授权配置尚未安装或无效，请联系维护人员完成接入。")}}
            autostart=agent.persistent
            if let health=try? await request("/health") {
                guard ours(health) else{throw ChengluError.message("本机业务端口由另一个数据实例占用。请先关闭该测试后台，避免连接到错误账户库。")}
                supervised=try await agent.registered();ready=true;detail=supervised ? "本机业务后台已连接，由系统维护运行" : "已有本机服务，可在空闲时重启并交由系统维护";return
            }
            try PortCheck.requireAvailable(19443);try PrivateFiles.directory(folder)
            try await agent.start();started=true;supervised=true
            let deadline=Date().addingTimeInterval(12)
            for _ in 0..<40 {
                if Date()>deadline{break}
                if let health=try? await request("/health"),ours(health){ready=true;detail="本机业务后台已连接，由系统维护运行";return}
                try await Task.sleep(nanoseconds:100_000_000)
            }
            throw ChengluError.message("后台已注册，但没有收到本实例健康响应，请检查端口与系统后台项目权限。")
        }catch{
            if started{try? await agent.stop()}
            supervised=(try? await agent.registered())==true;ready=false;detail=error.localizedDescription
        }
    }
    func setAutostart(_ enabled:Bool)async {
        guard !busy else{return};busy=true;defer{busy=false}
        do{try agent.setAutostart(enabled);autostart=agent.persistent;detail=enabled ? "登录启动项已写入；若系统禁用了后台项目，仍需在系统设置中开启" : "已取消登录启动；当前运行状态保持不变"}
        catch{detail=error.localizedDescription}
    }
    func stop(remove:Bool=false)async->Bool {
        guard !busy else{return false};busy=true;defer{busy=false}
        do {
            let response=try? await request("/health")
            let health=response.flatMap{ours($0) ? $0 : nil}
            let object=health.flatMap{try? JSONSerialization.jsonObject(with:$0) as? [String:Any]}
            var oldPID=(object?["pid"] as? NSNumber)?.int32Value
            if oldPID==nil,health != nil {oldPID=try await agent.listenerPID()}
            let registered=try await agent.registered()
            if registered{try await agent.stop()}
            else if health != nil {
                guard let pid=oldPID,BusinessAgent.processMatches(pid,node:agent.plan.node) else{throw ChengluError.message("旧服务无法核对进程身份，请从启动它的应用正常退出后重试。")}
                guard kill(pid,SIGTERM)==0 else{throw ChengluError.message("旧服务未能停止。")}
            }
            if let pid=oldPID {
                for _ in 0..<50 {if !BusinessAgent.processMatches(pid,node:agent.plan.node){break};try await Task.sleep(nanoseconds:100_000_000)}
                if BusinessAgent.processMatches(pid,node:agent.plan.node){throw ChengluError.message("服务仍在结束请求，请稍后重新检查；数据库没有删除。")}
            }
            if let data=try? await request("/health"),ours(data){throw ChengluError.message("本实例仍有健康响应，未将其标为已停止。")}
            if remove{try agent.setAutostart(false);try agent.removeSessionFile()}
            ready=false;supervised=false;autostart=agent.persistent
            detail=remove ? "后台启动项已移除，数据库与账户资料保留" : "业务后台已停止，数据库保留"
            return true
        }catch{detail=error.localizedDescription;await refreshAfterFailure();return false}
    }
    private func refreshAfterFailure()async {supervised=(try? await agent.registered())==true;autostart=agent.persistent;if let data=try? await request("/health"){ready=ours(data)}else{ready=false}}
    func publicKey()throws->String {if websiteManaged{return try WebsiteAuthority.read(folder).publicKeyPEM};return try String(contentsOf:folder.appendingPathComponent("public-key.pem"),encoding:.utf8)}
}

struct BusinessCenterView:View {
    @EnvironmentObject var model:AppModel
    @ObservedObject private var runtime=BusinessRuntime.shared
    var section:String="account"
    @LocalState private var showWebsiteAccounts=false
    @LocalState private var showManagedNetwork=false
    @LocalState private var showCoverage=false
    var body:some View {
        VStack(alignment:.leading,spacing:0){
            HStack(spacing:10){
                StatusPill(
                    text: runtime.websiteManaged ? "官网统一授权" : "本机业务沙箱",
                    icon: runtime.ready ? "checkmark.circle.fill" : "circle.dashed",
                    tone: runtime.ready ? .accent : .caution
                )
                if runtime.ready {
                    Button {
                        Task { await model.syncBusinessConfiguration() }
                    } label: {
                        Label("同步已绑定设备的出口", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12))
                    }
                    .controlSize(.small)
                    .disabled(!model.businessSyncAllowed)

                    if !runtime.websiteManaged {
                        Button {
                            NSWorkspace.shared.open(runtime.folder.appendingPathComponent("首次管理员登录.txt"))
                        } label: {
                            Label("管理员初始凭据", systemImage: "key.horizontal")
                                .font(.system(size: 12))
                        }
                        .controlSize(.small)
                    }
                }
                Spacer()
                HStack(spacing:8) {
                    Button("保障登记"){showCoverage=true}
                        .controlSize(.small)
                        .accessibilityIdentifier("business-coverage")
                    Button("自营网络"){showManagedNetwork=true}
                        .controlSize(.small)
                        .accessibilityIdentifier("business-network")
                    Button("我的账号"){showWebsiteAccounts=true}
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .background(Style.surface)
            Divider().opacity(0.6)

            if runtime.ready {
                BusinessWebView(
                    section:section=="network" ? "account" : section,
                    protectionGeneration:PreparationPolicy.connection(model.guardStatus,reachable:model.guardStatusReadable,now:Date()) == .ready ? model.guardStatus.generation : nil,
                    canActivate:{model.businessSyncAllowed},
                    onActivation:{value in if runtime.websiteManaged{return "官网设备只能通过原生验签激活入口绑定。"};return await model.acceptBusinessActivation(value)},
                    onWebsiteActivation:{value in await model.activateWebsiteDevice(value)}
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 18) {
                    Spacer()
                    Image(systemName: runtime.busy ? "gearshape.2" : "building.columns")
                        .font(.system(size: 42, weight: .light))
                        .foregroundStyle(Style.accent)
                    Text(runtime.websiteManaged ? "官网统一授权网关" : "本机业务中心尚未运行")
                        .font(.system(size: 22, weight: .semibold))
                    Text(runtime.detail)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    Button {
                        Task { await runtime.start() }
                    } label: {
                        Label(runtime.busy ? "正在启动服务…" : "启动本机业务服务", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(runtime.busy)
                    Text(runtime.websiteManaged ? "由官网核实订单与授权。请先完成官网接入，再领取激活码绑定这台电脑。" : "涵盖账户权益、套餐订单、测试余额、设备绑定、Claude 账号交付、服务工单与运营管理端，仅监听 127.0.0.1:19443。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                    Spacer()
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task{if section=="network"{showManagedNetwork=true};await runtime.start()}
        .onChange(of:model.businessNavigationID){_,_ in if model.businessSection=="network"{showManagedNetwork=true}}
        .sheet(isPresented:$showWebsiteAccounts){WebsiteAccountsView(canOpenPlatform:PreparationPolicy.connection(model.guardStatus,reachable:model.guardStatusReadable,now:Date()) == .ready,guardStatus:model.guardStatus,guardStatusReadable:model.guardStatusReadable,dependencies:.live)}
        .sheet(isPresented:$showManagedNetwork){ManagedNetworkView(dependencies:.live)}
        .sheet(isPresented:$showCoverage){ClaudeCoverageView(model:model.coverage)}
    }
}
struct BusinessWebView:NSViewRepresentable {
    let section:String
    let protectionGeneration:String?
    let canActivate:()->Bool
    let onActivation:([String:Any])async->String?
    let onWebsiteActivation:([String:Any])async->String?
    func makeCoordinator()->Coordinator{Coordinator(canActivate:canActivate,onActivation:onActivation,onWebsiteActivation:onWebsiteActivation)}
    func makeNSView(context:Context)->WKWebView {
        let config=WKWebViewConfiguration();config.userContentController.add(context.coordinator,name:"chengluBusiness")
        let web=WKWebView(frame:.zero,configuration:config);web.navigationDelegate=context.coordinator;web.uiDelegate=context.coordinator
        web.setValue(false, forKey: "drawsBackground")
        context.coordinator.observe(web)
        context.coordinator.section=section;web.load(URLRequest(url:URL(string:BusinessRuntime.origin.absoluteString+"/#"+section)!));return web
    }
    func updateNSView(_ web:WKWebView,context:Context){
        if context.coordinator.protectionGeneration != protectionGeneration {
            context.coordinator.protectionGeneration=protectionGeneration
            web.evaluateJavaScript("window.dispatchEvent(new Event('chenglu-protection-unavailable'))",completionHandler:nil)
        }
        if context.coordinator.section != section{context.coordinator.section=section;web.load(URLRequest(url:URL(string:BusinessRuntime.origin.absoluteString+"/#"+section)!))}
    }
    static func dismantleNSView(_ web:WKWebView,coordinator:Coordinator){coordinator.clearSecrets();coordinator.stopObserving();web.configuration.userContentController.removeScriptMessageHandler(forName:"chengluBusiness");web.stopLoading()}
    final class Coordinator:NSObject,WKNavigationDelegate,WKScriptMessageHandler,WKUIDelegate {
        var section="";var protectionGeneration:String?;let onActivation:([String:Any])async->String?
        let canActivate:()->Bool
        let onWebsiteActivation:([String:Any])async->String?
        weak var web:WKWebView?;var observers=[NSObjectProtocol]()
        init(canActivate:@escaping()->Bool,onActivation:@escaping([String:Any])async->String?,onWebsiteActivation:@escaping([String:Any])async->String?){self.canActivate=canActivate;self.onActivation=onActivation;self.onWebsiteActivation=onWebsiteActivation}
        func clearSecrets(){web?.evaluateJavaScript("window.dispatchEvent(new Event('chenglu-protection-unavailable'))",completionHandler:nil)}
        func observe(_ web:WKWebView){
            self.web=web
            for name in [NSApplication.didResignActiveNotification,NSApplication.didHideNotification,NSWindow.didResignKeyNotification]{
                observers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main){[weak self] note in
                    if let window=note.object as? NSWindow,window !== self?.web?.window{return}
                    self?.clearSecrets()
                })
            }
        }
        func stopObserving(){observers.forEach(NotificationCenter.default.removeObserver);observers=[]}
        func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
            guard let url=action.request.url else{decisionHandler(.cancel);return}
            if url.scheme=="http",url.host=="127.0.0.1",url.port==19443{decisionHandler(.allow);return}
            decisionHandler(.cancel)
            guard action.navigationType == .linkActivated,action.sourceFrame.isMainFrame,
                  action.sourceFrame.securityOrigin.protocol=="http",action.sourceFrame.securityOrigin.host=="127.0.0.1",action.sourceFrame.securityOrigin.port==19443,
                  ClaudeLaunchPolicy.allows(url) else{return}
            openClaude(url)
        }
        func openClaude(_ url:URL) {
            Task { @MainActor in
                do {
                    let status=try await ProtectionBridge.status()
                    guard ClaudeAccessPolicy.permits(status,uid:getuid()) else{throw ChengluError.message("防护状态已变化，请恢复全机防护后重新跳转。")}
                    self.clearSecrets()
                    guard NSWorkspace.shared.open(url) else{throw ChengluError.message("无法打开 Claude；请确认已安装官方桌面端，或选择打开网页版。")}
                }catch{let alert=NSAlert();alert.messageText="未能前往 Claude";alert.informativeText=error.localizedDescription;alert.runModal()}
            }
        }
        func webView(_ webView:WKWebView,runOpenPanelWith parameters:WKOpenPanelParameters,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping([URL]?)->Void) {
            guard frame.isMainFrame,frame.securityOrigin.protocol=="http",frame.securityOrigin.host=="127.0.0.1",frame.securityOrigin.port==19443 else{completionHandler(nil);return}
            let panel=NSOpenPanel();panel.canChooseFiles=true;panel.canChooseDirectories=false;panel.allowsMultipleSelection=parameters.allowsMultipleSelection
            panel.begin{result in completionHandler(result == .OK ? panel.urls : nil)}
        }
        func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage){
            guard message.frameInfo.isMainFrame,message.frameInfo.securityOrigin.protocol=="http",message.frameInfo.securityOrigin.host=="127.0.0.1",message.frameInfo.securityOrigin.port==19443,let body=message.body as? [String:Any],let kind=body["type"] as? String,let data=body["data"] as? [String:Any] else{return}
            if kind=="openClaude",let raw=data["url"] as? String,let url=URL(string:raw),ClaudeLaunchPolicy.allows(url){openClaude(url);return}
            if ["deviceActivated","deviceBindingReady","websiteActivate"].contains(kind),let requestID=body["requestId"] as? String,UUID(uuidString:requestID) != nil {
                Task { @MainActor [weak self] in
                    guard let self else{return}
                    var installation:String?
                    do{installation=try MachineIdentity.installation()}catch{}
                    let error:String?
                    if kind=="deviceBindingReady" {error=self.canActivate() ? nil : "请先进入开通前阻断、手动阻断或停止连接，再绑定设备。"}
                    else if kind=="websiteActivate"{error=await self.onWebsiteActivation(data)}
                    else{error=await self.onActivation(data)}
                    let reply:[String:Any]=["requestId":requestID,"ok":error==nil,"error":error ?? "","installation":installation ?? ""]
                    guard let bytes=try? JSONSerialization.data(withJSONObject:reply),let json=String(data:bytes,encoding:.utf8) else{return}
                    _ = try? await self.web?.evaluateJavaScript("window.dispatchEvent(new CustomEvent('chenglu-device-saved',{detail:"+json+"}))")
                }
            }
            if kind=="saveAttachment",let name=data["name"] as? String,name.count<=120,!name.contains("/"),!name.contains("\\"),!name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),let mime=data["mime"] as? String,["image/png","image/jpeg","text/plain","application/json"].contains(mime),let raw=data["base64"] as? String,raw.count<=700000,let bytes=Data(base64Encoded:raw),bytes.count<=512000 {
                let panel=NSSavePanel();panel.nameFieldStringValue=name;panel.title="保存工单附件"
                panel.begin{result in guard result == .OK,let url=panel.url else{return};do{try bytes.write(to:url,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)}catch{let alert=NSAlert();alert.messageText="附件未能保存";alert.informativeText=error.localizedDescription;alert.runModal()}}
            }
        }
    }
}

struct BusinessServiceSettings:View {
    @EnvironmentObject var model:AppModel
    @ObservedObject private var runtime=BusinessRuntime.shared
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label(runtime.ready ? "本机业务服务已连接" : "本机业务服务未就绪",systemImage:runtime.ready ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundStyle(runtime.ready ? Style.accent : .secondary)
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                StatusPill(text: "127.0.0.1:19443", tone: runtime.ready ? .accent : .neutral)
            }
            Text(runtime.detail).font(.system(size:12)).foregroundStyle(.secondary)
            Toggle("注册业务后台登录启动",isOn:Binding(get:{runtime.autostart},set:{enabled in Task{await runtime.setAutostart(enabled)}})).disabled(runtime.busy)
            Text("关闭客户端窗口后，业务后台由系统继续维护；异常退出会尝试重启。登录启动为单独设置，数据库仅保存在本机。验证副本与普通版不能同时占用业务端口。").font(.system(size:12)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("启动 / 检查"){Task{await runtime.start()}}
                Button("重启后台"){Task{if await runtime.stop(){await runtime.start()}}}.disabled(model.guardBusy || model.screeningBusy || (model.hasActiveSession && !model.preactivationActive && model.guardStatus.phase != "blocked"))
                Button("停止后台"){Task{_ = await runtime.stop()}}.disabled(model.hasActiveSession)
                Button("移除后台启动项"){Task{_ = await runtime.stop(remove:true)}}.disabled(model.hasActiveSession)
            }.disabled(runtime.busy || model.guardBusy || model.working)
            Button("查看系统后台项目设置"){NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)}.buttonStyle(.link)
        }.task{await runtime.refresh()}
    }
}
