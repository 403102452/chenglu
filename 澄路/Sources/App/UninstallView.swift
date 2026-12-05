import SwiftUI
import AppKit
import Security
import UniformTypeIdentifiers
import Darwin

@MainActor
final class UninstallModel:ObservableObject {
    @Published var target:URL
    @Published var detail="先退出所选客户端及其他澄路窗口，再开始卸载。"
    @Published var busy=false
    @Published var complete=false
    @Published var error:String?
    private let home=FileManager.default.homeDirectoryForCurrentUser
    private let identifiers=["com.fengyu.chenglu","com.fengyu.chenglu.qa"]
    init(){
        let args=CommandLine.arguments
        if let i=args.firstIndex(of:"--target"),i+1<args.count{target=URL(fileURLWithPath:args[i+1])}
        else{target=Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("澄路.app")}
    }
    func select(){
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.canChooseFiles=true;panel.allowedContentTypes=[.applicationBundle];panel.allowsMultipleSelection=false
        panel.begin{result in if result == .OK,let url=panel.url{self.target=url;self.error=nil}}
    }
    private func layout()throws->UserRemovalLayout {
        let appSupport=home.appendingPathComponent("Library/Application Support")
        var identifier=Bundle(url:target)?.bundleIdentifier
        if identifier==nil {
            // Resume a known unfinished receipt when the app has already moved
            // to Trash. Paths are checked again by UserRemoval before any action.
            for candidate in identifiers {
                let work=appSupport.appendingPathComponent("Chenglu-Uninstall-"+candidate),file=work.appendingPathComponent("receipt.json")
                var st=stat()
                if lstat(file.path,&st)==0,st.st_uid==getuid(),(st.st_mode&S_IFMT)==S_IFREG,st.st_size<=1_048_576,
                   let bytes=try? Data(contentsOf:file),let r=try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],r["application"] as? String==target.path,r["completed"] as? Bool==false{identifier=candidate;break}
            }
        }
        guard let identifier,identifiers.contains(identifier),target.pathExtension=="app",target != Bundle.main.bundleURL else{throw ChengluError.message("请选择澄路或澄路验证的应用包；不能选择其他应用。")}
        let data=appSupport.appendingPathComponent(identifier.hasSuffix(".qa") ? "ChengluValidation" : "Chenglu")
        var extra=["Library/Preferences/"+identifier+".plist","Library/Caches/"+identifier,"Library/WebKit/"+identifier,"Library/Saved Application State/"+identifier+".savedState"].map{home.appendingPathComponent($0)}
        extra.append(updateDirectory())
        var companions=[URL]()
        if identifier=="com.fengyu.chenglu" {
            let recovery=target.deletingLastPathComponent().appendingPathComponent("澄路网络恢复.app")
            // A missing companion on retry is still part of the same fixed plan.
            if !FileManager.default.fileExists(atPath:recovery.path) || Bundle(url:recovery)?.bundleIdentifier=="com.fengyu.chenglu.recovery"{companions=[recovery]}
            else{throw ChengluError.message("同目录的恢复工具身份不匹配，未清理。")}
        }
        return UserRemovalLayout(identifier:identifier,data:data,application:target,extra:extra,companions:companions,work:appSupport.appendingPathComponent("Chenglu-Uninstall-"+identifier))
    }
    private func requireOtherClientsClosed()throws {
        let running=NSWorkspace.shared.runningApplications.filter{$0.processIdentifier != getpid() && ["com.fengyu.chenglu","com.fengyu.chenglu.qa","com.fengyu.chenglu.recovery"].contains($0.bundleIdentifier ?? "")}
        guard running.isEmpty else{throw ChengluError.message("请先从其他澄路客户端选择退出，并关闭恢复工具。卸载工具不会强制终止它们。")}
    }
    private func updateDirectory()->URL {
        let parent=target.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let canonical=parent.appendingPathComponent(target.lastPathComponent)
        return parent.appendingPathComponent(".chenglu-update-"+UpdatePackage.digest(Data(canonical.path.utf8)).prefix(16))
    }
    private func lockUpdates()throws->Int32 {
        let directory=updateDirectory();var st=stat()
        if lstat(directory.path,&st) != 0 {guard errno==ENOENT else{throw ChengluError.message("无法读取更新恢复目录。")};return -1}
        guard (st.st_mode&S_IFMT)==S_IFDIR,st.st_uid==getuid(),st.st_mode&0o077==0 else{throw ChengluError.message("更新恢复目录归属或权限异常，未清理。")}
        let fd=open(directory.appendingPathComponent("lock").path,O_RDWR|O_CREAT|O_NOFOLLOW,0o600)
        guard fd>=0 else{throw ChengluError.message("无法锁定更新流程。")}
        guard fstat(fd,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_uid==getuid(),st.st_nlink==1,st.st_mode&0o077==0,flock(fd,LOCK_EX|LOCK_NB)==0 else{close(fd);throw ChengluError.message("更新仍在运行或锁文件异常，请完成更新后再卸载。")}
        return fd
    }
    func run()async {
        guard !busy,!complete else{return};busy=true;error=nil;defer{busy=false}
        do {
            try requireOtherClientsClosed()
            let plan=try layout(),transaction=try UserRemoval(plan),ids=try transaction.credentialIDs()
            let updateLock=try lockUpdates()
            defer{if updateLock>=0{flock(updateLock,LOCK_UN);close(updateLock)}}
            if FileManager.default.fileExists(atPath:target.path){
                let result=try await Runner.run("/usr/bin/codesign",["--verify","--deep","--strict",target.path]);guard result.status==0 else{throw ChengluError.message("所选应用签名校验失败，未执行其中的程序。")}
                let own=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String,selected=Bundle(url:target)?.object(forInfoDictionaryKey:"CFBundleVersion") as? String
                guard own==selected,Bundle(url:target)?.object(forInfoDictionaryKey:"ChengluSupportsUninstall") as? Bool==true else{throw ChengluError.message("请使用与客户端同一版本的卸载工具；旧版本需要先更新。")}
            }
            try await transaction.run(credentialIDs:ids,effects:UserRemovalEffects(
                restoreSystem:{
                    try self.requireOtherClientsClosed();self.detail="正在恢复网络并卸载系统防护后台…"
                    try await ProtectionBridge.authorize(["uninstall-guard",String(getuid())])
                    try await Runner.authorizeProxy("restore")
                },
                stopBackgrounds:{
                    try self.requireOtherClientsClosed();self.detail="正在移除登录项和业务后台…"
                    if FileManager.default.fileExists(atPath:plan.application.path) {
                        let cli=plan.application.appendingPathComponent("Contents/MacOS/ChengluCLI")
                        let identity=try await Runner.run(cli.path,["installation-info"])
                        guard identity.status==0,let object=try JSONSerialization.jsonObject(with:Data(identity.output.utf8)) as? [String:Any],object["bundleID"] as? String==plan.identifier else{throw ChengluError.message("登录项清理程序身份不匹配。")}
                        let result=try await Runner.run(cli.path,["unregister-login"],timeout:30);guard result.status==0 else{throw ChengluError.message("客户端登录项尚未移除，数据保留，请重试。")}
                    }else{guard try transaction.applicationRemovalStarted() else{throw ChengluError.message("客户端提前丢失，不能确认登录项已清理。")}}
                    let business=BusinessAgent(plan:BusinessAgentPlan(node:plan.application.appendingPathComponent("Contents/Resources/node"),folder:plan.data.appendingPathComponent("business"),userHome:self.home,port:19443))
                    try await business.stop();try business.setAutostart(false);try business.removeSessionFile()
                    // Do not stop an unidentified/manual service occupying the port.
                    var free=false
                    for _ in 0..<20 {if (try? PortCheck.requireAvailable(19443)) != nil{free=true;break};try await Task.sleep(nanoseconds:100_000_000)}
                    guard free else{throw ChengluError.message("本机业务端口仍被占用，请正常退出对应服务后重试；数据库尚未删除。")}
                    self.detail="正在清理关联凭据并将本机数据移入废纸篓…"
                },
                deleteCredential:{id in
                    let status=SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.fengyu.chenglu.subscription",kSecAttrAccount as String:id.uuidString] as CFDictionary)
                    guard status==errSecSuccess || status==errSecItemNotFound else{throw ChengluError.message("钥匙串项目未能移除，暂存数据与进度保留，请解锁钥匙串后重试。")}
                },
                trash:{url in
                    try await withCheckedThrowingContinuation {continuation in
                        NSWorkspace.shared.recycle([url]){result,error in
                            if let error{continuation.resume(throwing:error)}
                            else if let destination=result[url]{continuation.resume(returning:destination)}
                            else{continuation.resume(throwing:ChengluError.message("没有收到废纸篓移动结果，恢复记录保留。"))}
                        }
                    }
                }))
            complete=true;detail="所选客户端、关联配置与缓存已移入废纸篓；系统后台、业务启动项和关联钥匙串项目已移除。卸载工具及不含凭据的进度记录保留，可稍后自行移除。"
        }catch{self.error=error.localizedDescription;detail="卸载尚未完成。不要清空废纸篓；恢复记录保留，可以重试。"}
    }
}

struct UninstallView:View {
    @StateObject private var model=UninstallModel()
    @LocalState private var confirmed=false
    @LocalState private var showConfirm=false
    var body:some View {
        VStack(alignment:.leading,spacing:20){
            Text("卸载澄路").font(.largeTitle.bold())
            Text("会恢复普通联网，真实出口 IP 可见。所选客户端的账户数据库、配置、缓存及关联凭据会清理；同目录的网络恢复工具一并移入废纸篓。系统防护后台由普通版和验证版共用，卸载后其他副本也需重新安装后台。").foregroundStyle(.secondary)
            Text(model.target.path).font(.system(.body,design:.monospaced)).textSelection(.enabled)
            if !model.complete {Button("选择客户端应用…"){model.select()}.disabled(model.busy)}
            Divider();Text(model.detail)
            if model.busy {ProgressView()}
            if let error=model.error{Text(error).foregroundStyle(.red).textSelection(.enabled)}
            if !model.complete {
                Toggle("我确认清理所选客户端的本机数据及关联凭据，并已退出其他澄路窗口",isOn:$confirmed).disabled(model.busy)
                Button(model.error==nil ? "开始卸载" : "重试未完成的卸载",role:.destructive){showConfirm=true}.disabled(!confirmed || model.busy)
            }else{Button("打开废纸篓"){NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))}}
            Text("失败时保留恢复材料。钥匙串凭据删除后，订阅需要重新导入；本机账户需要还原数据库副本才能恢复，没有副本需重新创建。此工具不处理其他 macOS 用户的数据。").font(.footnote).foregroundStyle(.secondary)
        }.padding(36).frame(minWidth:660,minHeight:510)
        .confirmationDialog("确认恢复普通联网并卸载所选客户端？",isPresented:$showConfirm,titleVisibility:.visible){Button("确认卸载",role:.destructive){Task{await model.run()}};Button("取消",role:.cancel){}}
    }
}
