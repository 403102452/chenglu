import Foundation
import SwiftUI
import AppKit

private struct ReleaseFeed:Decodable {
    let envelope:SignedEnvelope
    let sha256:String
    let size:Int64
    let path:String
}
private final class LocalUpdateSessionDelegate:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
}
@MainActor
final class AppUpdater:ObservableObject {
    static let shared=AppUpdater()
    @Published var busy=false
    @Published var detail="更新来自本机管理端，下载后验证发布签名与应用签名。"
    @Published var receipt:UpdateReceipt?
    @Published var recoveryNeeded=false
    @Published var automatic=UserDefaults.standard.object(forKey:"chenglu.update.automatic") as? Bool ?? true {
        didSet{UserDefaults.standard.set(automatic,forKey:"chenglu.update.automatic")}
    }
    private var started=false
    private var startupHold=false
    private var process:Process?
    private var polling:Task<Void,Never>?
    private var app:URL {Bundle.main.bundleURL}
    private func transaction()throws->UpdateTransaction {try UpdateTransaction(target:app,publicKey:UpdateLaunch.key(in:app))}
    func refresh() {
        do {receipt=try transaction().status()}catch{detail=error.localizedDescription}
    }
    func windowReady(model:AppModel) {
        guard !started else{return};started=true;refresh()
        let pending=UpdateLaunch.needsStartupHold();recoveryNeeded=pending
        if CommandLine.arguments.contains("--chenglu-update-ack") {
            startupHold=true;model.working=true
            do{try UpdateLaunch.acknowledgeLaunch()}catch{detail=error.localizedDescription;return}
            Task {
                let deadline=CaptivePolicy.continuousSeconds()+50
                while CaptivePolicy.continuousSeconds()<deadline {
                    refresh()
                    if receipt?.phase=="confirmed" {
                        startupHold=false;recoveryNeeded=false;model.working=false;detail="更新已完成，上一版本已保留。"
                        if FileManager.default.fileExists(atPath:Paths.root.appendingPathComponent("business-device-id").path){await BusinessRuntime.shared.start()}
                        scheduleAutomaticCheck();return
                    }
                    try? await Task.sleep(nanoseconds:200_000_000)
                }
                detail="更新未完成确认，请使用“恢复未完成更新”。"
            }
        }else if pending {
            startupHold=true;model.working=true;detail="上次更新未完成启动确认。请恢复未完成更新，恢复前暂不启动连接与业务后台。"
        }else{scheduleAutomaticCheck()}
    }
    private func scheduleAutomaticCheck() {
        guard polling==nil else{return}
        polling=Task { [weak self] in
            try? await Task.sleep(nanoseconds:10_000_000_000)
            while !Task.isCancelled {
                guard let self else{return}
                if self.automatic && !self.busy && BusinessRuntime.shared.ready && self.receipt?.phase != "prepared" {await self.check()}
                try? await Task.sleep(nanoseconds:900_000_000_000)
            }
        }
    }
    func check()async {
        guard !busy,!startupHold else{return};busy=true;defer{busy=false}
        do {
            let tx=try transaction()
            if let state=try tx.status(),["preparing","prepared","installing","installed","rollbackPending"].contains(state.phase){receipt=state;throw ChengluError.message("已有待处理更新，请先安装、取消或恢复。")}
            await BusinessRuntime.shared.start();guard BusinessRuntime.shared.ready else{throw ChengluError.message(BusinessRuntime.shared.detail)}
            var components=URLComponents(url:BusinessRuntime.origin.appendingPathComponent("api/updates/latest"),resolvingAgainstBaseURL:false)!
            components.queryItems=[URLQueryItem(name:"bundleID",value:Bundle.main.bundleIdentifier ?? "")]
            let configuration=URLSessionConfiguration.ephemeral;configuration.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0];configuration.timeoutIntervalForRequest=8
            let session=URLSession(configuration:configuration,delegate:LocalUpdateSessionDelegate(),delegateQueue:nil);defer{session.invalidateAndCancel()}
            let (data,response)=try await session.data(from:components.url!)
            guard let http=response as? HTTPURLResponse,http.statusCode==200,data.count<=2*1024*1024,let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],let payload=object["data"] else{throw ChengluError.message("本机更新服务响应无效。")}
            if payload is NSNull{detail="本机管理端没有此客户端的可用更新。";return}
            let feed=try JSONDecoder().decode(ReleaseFeed.self,from:JSONSerialization.data(withJSONObject:payload))
            guard feed.sha256.range(of:#"^[a-f0-9]{64}$"#,options:.regularExpression) != nil,feed.path=="/api/updates/packages/"+feed.sha256,(12...513*1024*1024).contains(feed.size) else{throw ChengluError.message("更新下载地址或大小无效。")}
            let key=try UpdateLaunch.key(in:app),manifest=try UpdatePackage.verifyEnvelope(JSONEncoder().encode(feed.envelope),publicKey:key)
            let build=Int(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "0") ?? 0
            if manifest.build<=build {detail="当前已是本机发布的最新构建。";return}
            try manifest.requireUpgrade(bundleID:Bundle.main.bundleIdentifier ?? "",currentBuild:build,currentVersion:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.0.0",minimumBuild:tx.minimumBuild(),osMajor:ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
            detail="正在下载并验证 \(manifest.version)（构建 \(manifest.build)）…"
            // Use a private random destination and a hard transfer-size limit.
            let file=tx.directory.appendingPathComponent(".download-"+UUID().uuidString+".clupdate")
            guard FileManager.default.createFile(atPath:file.path,contents:Data(),attributes:[.posixPermissions:0o600]) else{throw ChengluError.message("无法创建更新下载文件。")}
            defer{try? FileManager.default.removeItem(at:file)}
            let result=try await Runner.run("/usr/bin/curl",["-q","--fail","--silent","--show-error","--noproxy","*","--proto","=http","--max-time","120","--connect-timeout","5","--max-filesize",String(feed.size),"--output",file.path,BusinessRuntime.origin.absoluteString+feed.path],timeout:125)
            guard result.status==0 else{throw ChengluError.message("更新下载失败或被撤下，没有替换应用。")}
            let target=app
            receipt=try await Task.detached(priority:.utility){
                let downloaded=try UpdatePackage.verify(file,publicKey:key)
                guard downloaded.build==manifest.build,downloaded.version==manifest.version,downloaded.bundleID==manifest.bundleID,try Self.fileDigest(file)==feed.sha256 else{throw ChengluError.message("下载内容与已验证发布记录不一致。")}
                return try UpdateTransaction(target:target,publicKey:key).prepare(package:file)
            }.value
            detail="更新已下载并验证。安装前请断开连接、卸载网络后台；可以稍后再安装。"
        }catch{detail=error.localizedDescription;refresh()}
    }
    nonisolated private static func fileDigest(_ file:URL)throws->String {
        // The package verifier has already bounded size and rejected links.
        let data=try Data(contentsOf:file,options:.mappedIfSafe);return UpdatePackage.digest(data)
    }
    func importPackage()async {
        guard !busy,!startupHold else{return}
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false;panel.message="选择由本机发布密钥签名的 .clupdate 更新包。"
        guard panel.runModal() == .OK,let file=panel.url else{return}
        busy=true;defer{busy=false}
        do{let target=app,key=try UpdateLaunch.key(in:app);receipt=try await Task.detached(priority:.utility){try UpdateTransaction(target:target,publicKey:key).prepare(package:file)}.value;detail="更新包已验证，可以稍后安装。"}
        catch{detail=error.localizedDescription;refresh()}
    }
    func discard()async {
        guard !busy,!startupHold else{return};busy=true;defer{busy=false}
        do{let target=app,key=try UpdateLaunch.key(in:app);receipt=try await Task.detached{try UpdateTransaction(target:target,publicKey:key).discard()}.value;detail="暂存或失败版本已清理，当前版本保持不变。"}
        catch{detail=error.localizedDescription}
    }
    func run(_ operation:String,model:AppModel)async {
        guard !busy,(!model.working || startupHold),!model.hasActiveSession,!model.guardBusy,!model.phase.isBusy else{detail="请等待当前操作结束并断开连接。";return}
        guard !model.guardStatus.installed else{detail="请先在后台服务中卸载网络防护后台；账户和配置保留，更新后可重新启用防护。";return}
        busy=true;model.working=true;defer{busy=false;if !AppDelegate.updateExitAuthorized{model.working=startupHold}}
        do {
            guard await BusinessRuntime.shared.stop() else{throw ChengluError.message(BusinessRuntime.shared.detail)}
            let target=app;try await Task.detached{try UpdateLaunch.requireIdle(target,excluding:[getpid()])}.value
            let tx=try transaction(),nonce=UUID().uuidString,p=Process()
            p.executableURL=app.appendingPathComponent("Contents/MacOS/ChengluUpdater");p.arguments=[operation,app.path,String(getpid()),nonce]
            p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
            try p.run();process=p
            let deadline=CaptivePolicy.continuousSeconds()+10
            while p.isRunning && CaptivePolicy.continuousSeconds()<deadline {
                if let ready=try tx.readSignal("ready",token:nonce),ready["pid"]==String(p.processIdentifier),ready["operation"]==operation {AppDelegate.updateExitAuthorized=true;NSApp.terminate(nil);return}
                if let result=try tx.readSignal("result",token:nonce){throw ChengluError.message(result["message"] ?? "更新准备失败。")}
                try await Task.sleep(nanoseconds:100_000_000)
            }
            let result=try tx.readSignal("result",token:nonce)
            throw ChengluError.message(result?["message"] ?? "更新程序未就绪，客户端保持打开。")
        }catch{detail=error.localizedDescription}
    }
}

struct UpdateSettings:View {
    @EnvironmentObject var model:AppModel
    @ObservedObject private var updater=AppUpdater.shared
    @LocalState private var operation="install"
    @LocalState private var confirm=false
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Toggle("自动检查并下载本机更新",isOn:$updater.automatic)
            Text(updater.detail).font(.system(size:12)).foregroundStyle(.secondary).textSelection(.enabled)
            if let state=updater.receipt {Text("\(state.next.version) · 构建 \(state.next.build) · \(phase(state.phase))").font(.system(size:12));if !state.next.notes.isEmpty{Text(state.next.notes).font(.system(size:12)).foregroundStyle(.secondary)}}
            HStack {
                Button("检查更新"){Task{await updater.check()}}
                if updater.receipt?.phase=="prepared" {
                    Button("安装并重新打开"){operation="install";confirm=true}
                    Button("取消此更新"){Task{await updater.discard()}}
                }
                if let state=updater.receipt,["preparing","installing","installed","rollbackPending"].contains(state.phase){Button("恢复未完成更新"){operation="recover";confirm=true}}
                if updater.recoveryNeeded && updater.receipt==nil{Button("打开更新恢复目录"){if let tx=try? UpdateTransaction(target:Bundle.main.bundleURL,publicKey:UpdateLaunch.key(in:Bundle.main.bundleURL)){NSWorkspace.shared.open(tx.directory)}}}
                if updater.receipt?.phase=="rolledBack" {Button("清理失败版本"){Task{await updater.discard()}}}
                if updater.busy{ProgressView().controlSize(.small)}
            }.disabled(updater.busy)
            DisclosureGroup("手动更新与版本回退") {
                VStack(alignment:.leading,spacing:10){
                    Button("导入更新包"){Task{await updater.importPackage()}}
                    if updater.receipt?.phase=="confirmed" {Button("恢复上一版本"){operation="rollback";confirm=true}}
                    Text("安装会退出客户端，保留账号与配置；更新期间不提供网络防护。新版未完成启动确认时会自动恢复旧版本。").font(.callout).foregroundStyle(.secondary)
                }.disabled(updater.busy)
            }
        }.onAppear{updater.refresh()}
        .confirmationDialog(operation=="install" ? "安装并重新打开客户端？" : "恢复客户端版本？",isPresented:$confirm,titleVisibility:.visible) {
            Button("继续"){Task{await updater.run(operation,model:model)}}
            Button("取消",role:.cancel){}
        }message:{Text("请先断开连接并卸载网络防护后台。更新只替换当前用户拥有的应用，配置、账户与业务记录保留。")}
    }
    private func phase(_ value:String)->String { ["preparing":"正在暂存","prepared":"等待安装","installing":"正在替换","installed":"等待启动确认","confirmed":"已安装","rollbackPending":"等待恢复","rolledBack":"已恢复旧版","cancelled":"已取消"][value] ?? value }
}
