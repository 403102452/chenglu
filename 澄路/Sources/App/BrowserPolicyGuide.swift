import SwiftUI
import AppKit

@MainActor final class BrowserPolicyGuideModel:ObservableObject {
    struct Status:Identifiable {let id:String;let name:String;let configured:Bool}
    struct Effects {
        var prepare:()throws->URL
        var exists:(URL)->Bool
        var open:(URL)->Bool
        var reveal:(URL)->Void
        var read:()->[Status]
        static var live:Self {.init(prepare:{try BrowserProtection.prepare("all")},exists:{FileManager.default.fileExists(atPath:$0.path)},open:{NSWorkspace.shared.open($0)},reveal:{NSWorkspace.shared.activateFileViewerSelecting([$0])},read:{
            BrowserProtection.browsers.filter{NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0.bundleID) != nil}.map{.init(id:$0.bundleID,name:$0.name,configured:BrowserProtection.evidence(bundleID:$0.bundleID).configured)}
        })}
    }
    static let settingsURL=URL(string:"x-apple.systempreferences:com.apple.Profiles-Settings.extension")!
    static let settingsPath="系统设置 → 通用 → 设备管理"
    static let missingInstructions="如果停在设置首页，请按上方路径进入；找不到“设备管理”时，在系统设置搜索“描述文件”。旧版系统可在“隐私与安全性”底部查找。没有“已下载”或文件已消失时，回到这里重新打开安装文件。"
    @Published var file:URL?
    @Published var message=""
    @Published var issue=""
    @Published var statuses=[Status]()
    @Published var checkedAt:Date?
    private let effects:Effects
    init(effects:Effects = .live){self.effects=effects;let url=BrowserProtection.profileURL;if effects.exists(url){file=url}}
    func prepareAndOpen()throws {
        issue="";message=""
        do{
            let url=try effects.prepare();file=url
            message="已在本机生成“\(url.lastPathComponent)”。系统中显示为“\(BrowserPolicyProfile.displayName)”。文件已生成，安装仍需你确认。"
            guard effects.open(url) else{throw ChengluError.message("文件已生成，但未能打开。点击“在 Finder 中查看文件”，双击该文件后按第 2 步安装。")}
        }catch{issue=(error as? ChengluError)?.errorDescription ?? "无法生成安装文件，请检查本机存储后重试。";throw error}
    }
    func prepare(){try? prepareAndOpen()}
    func reveal(){
        guard let file,effects.exists(file) else{issue="安装文件已不存在，请先点击“生成并打开安装文件”。";self.file=nil;return}
        issue="";effects.reveal(file)
    }
    func settings(){
        issue=""
        if effects.open(Self.settingsURL){message="已请求打开“设备管理”。请在“已下载”中打开“\(BrowserPolicyProfile.displayName)”并确认安装；如果仍停在首页，请按第 2 步路径查找。"}
        else{issue="未能直达设备管理。请手动进入 \(Self.settingsPath)，或搜索“描述文件”。"}
    }
    func refresh(){statuses=effects.read();checkedAt=Date()}
}

struct BrowserPolicyGuide:View {
    @ObservedObject var guide:BrowserPolicyGuideModel
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            Text("这是什么？").font(.headline)
            Text("这是澄路在本机生成的 macOS 浏览器保护配置文件（.mobileconfig）。安装后，Chrome、Edge、Brave 和 Firefox 会限制可能绕过代理的 WebRTC 连接，减少暴露本机网络地址的机会。Safari 不适用此配置。文件只包含浏览器设置，不包含证书、VPN、远程管理或账号配置。")
                .fixedSize(horizontal:false,vertical:true)
            Text("可能影响部分网页语音、视频通话。你可以按下方方法移除，恢复浏览器原有设置。").foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
            Divider()
            step("1","生成并打开配置文件") {
                Text("文件名：\(BrowserProtection.profileURL.lastPathComponent)")
                Text("系统中显示：\(BrowserPolicyProfile.displayName)").textSelection(.enabled)
                Button(guide.file==nil ? "生成并打开安装文件":"重新打开安装文件"){guide.prepare()}.buttonStyle(.borderedProminent).accessibilityIdentifier("browser-profile-prepare")
                if let file=guide.file {
                    Text("保存位置：\(file.path)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Button("在 Finder 中查看文件"){guide.reveal()}.accessibilityIdentifier("browser-profile-reveal")
                }
            }
            step("2","在 macOS 中确认安装") {
                Text(BrowserPolicyGuideModel.settingsPath).fontWeight(.semibold).textSelection(.enabled)
                Text("在“已下载”区域，双击“\(BrowserPolicyProfile.displayName)”，查看内容后按系统提示点击“继续”或“安装”。如系统要求密码，请输入这台 Mac 的登录密码。")
                    .fixedSize(horizontal:false,vertical:true)
                Button("打开设备管理，确认安装"){guide.settings()}.accessibilityIdentifier("browser-profile-settings")
                Text(BrowserPolicyGuideModel.missingInstructions).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            step("3","重开浏览器，检查是否生效") {
                Text("先保存网页中的工作，按 ⌘Q 完全退出浏览器，再重新打开。返回这里点击“检查设置是否生效”。客户端会读回策略，随后可运行浏览器实测；不会仅凭点击按钮就标为通过。")
                    .fixedSize(horizontal:false,vertical:true)
                Button("检查设置是否生效"){guide.refresh()}.accessibilityIdentifier("browser-profile-check")
                if let date=guide.checkedAt {
                    Text("最近检查：\(date.formatted(date:.omitted,time:.shortened)) · 此处核对配置，实际网络结果以浏览器实测为准。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if guide.statuses.isEmpty{Text("未发现支持此配置的浏览器。请先安装 Chrome、Edge、Brave 或 Firefox；Safari 可单独运行实测。").foregroundStyle(.secondary)}
                    ForEach(guide.statuses){status in
                        Label(status.name+"："+(status.configured ? "保护设置已生效":"尚未读到生效设置，请完成第 2 步后重试"),systemImage:status.configured ? "checkmark.circle":"exclamationmark.circle")
                            .foregroundStyle(status.configured ? Color.teal:Color.orange).fixedSize(horizontal:false,vertical:true)
                    }
                }
            }
            if !guide.message.isEmpty{Text(guide.message).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("browser-profile-feedback")}
            if !guide.issue.isEmpty{Label(guide.issue,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("browser-profile-error")}
            DisclosureGroup("如何关闭保护或移除配置？") {
                Text("进入 \(BrowserPolicyGuideModel.settingsPath)，在已安装的列表中选择“\(BrowserPolicyProfile.displayName)”并点击移除（−）。完成后重开浏览器，再运行实测。移除只取消这份配置施加的限制；其他配置仍可能影响浏览器。")
                    .fixedSize(horizontal:false,vertical:true)
            }
        }.font(.callout).padding(.vertical,8)
        .onAppear{guide.refresh()}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in guide.refresh()}
    }
    private func step<Content:View>(_ number:String,_ title:String,@ViewBuilder content:()->Content)->some View {
        HStack(alignment:.top,spacing:12){
            Text(number).font(.headline).foregroundStyle(.teal).frame(width:26,height:26).background(Color.teal.opacity(0.1),in:Circle()).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:8){Text("第 \(number) 步 · "+title).font(.headline);content()}.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}
