import Foundation
import Darwin
import ServiceManagement
import UserNotifications

let usage="""
澄路 0.2.0 macOS 命令行
  ChengluCLI status                  查看防护后台状态
  ChengluCLI doctor                  读取系统检查事实
  ChengluCLI deep-check-status       查看一分钟观察结果
  ChengluCLI connect <nodes.json>    使用仅含 proxies 的 JSON 开启防护
  ChengluCLI select <节点名称>        选择当前出口内的线路
  ChengluCLI pause <10|30|60>        定时暂停普通流量代理
  ChengluCLI wifi-login              认证Wi-Fi暂停，最多10分钟，线路恢复即结束
  ChengluCLI time-check              经当前代理交叉检查HTTPS参考时间
  ChengluCLI time-sync               管理员授权后重新测量、校准并读回时间
  ChengluCLI resume | block | stop   恢复防护 / 阻断外网 / 停止并恢复
  ChengluCLI deep-check              启动一分钟物理接口观察
  ChengluCLI preactivate             无出口时先阻断公网，只保留IPv4局域网
  ChengluCLI install-service         安装系统防护服务
  ChengluCLI recover                 独立恢复系统网络
  ChengluCLI quit-service            恢复网络并停止系统后台，保留安装
  ChengluCLI uninstall-service       恢复网络并卸载后台；保留用户数据
  ChengluCLI installation-info       只读检查当前应用身份和登录项状态
  ChengluCLI unregister-login        移除当前应用登录项与通知
系统操作由 macOS 提示管理员授权。不会绕过授权或关闭其他客户端。
"""
func printJSON(_ value:[String:Any])throws {let bytes=try JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]);print(String(decoding:bytes,as:UTF8.self))}
func authorize(_ args:[String])throws {
    let helper=URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("ChengluHelper")
    guard FileManager.default.isExecutableFile(atPath:helper.path) else{throw ChengluError.message("请从完整的澄路应用包运行此命令。")}
    let script="""
    on run argv
      set cmd to quoted form of item 1 of argv
      repeat with arg in rest of argv
        set cmd to cmd & " " & quoted form of arg
      end repeat
      return do shell script cmd with administrator privileges
    end run
    """
    let process=Process();process.executableURL=URL(fileURLWithPath:"/usr/bin/osascript");process.arguments=["-e",script,helper.path]+args
    try process.run();process.waitUntilExit();guard process.terminationStatus==0 else{throw ChengluError.message("管理员操作未完成。")}
}
func control(_ request:[String:Any])throws {
    let file=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-cli-"+UUID().uuidString+".json")
    defer{try? FileManager.default.removeItem(at:file)}
    let bytes=try JSONSerialization.data(withJSONObject:request,options:.withoutEscapingSlashes)
    guard FileManager.default.createFile(atPath:file.path,contents:bytes,attributes:[.posixPermissions:0o600]) else{throw ChengluError.message("无法创建私有操作请求。")}
    try authorize(["guard-control",String(getuid()),file.path]);try printJSON(GuardIPC.request(["action":"status"]))
}
func ensureInstalled()throws {
    let folder=URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    let identity=try ServiceComponentIdentity(helperURL:folder.appendingPathComponent("ChengluHelper"),engineURL:folder.deletingLastPathComponent().appendingPathComponent("Resources/mihomo"))
    if try identity.requiresInstall(try? GuardIPC.request(["action":"status"],timeoutSeconds:2)) {
        try authorize(["install-guard",String(getuid())])
        guard try !identity.requiresInstall(GuardIPC.request(["action":"status"],timeoutSeconds:2)) else{throw ChengluError.message("后台组件尚未与当前应用一致。")}
    }
}
do {
    guard getuid() != 0 else{throw ChengluError.message("请以登录用户运行；需要时由macOS单独请求管理员授权。")}
    let args=Array(CommandLine.arguments.dropFirst())
    if args.isEmpty || args==["--help"] || args==["help"] {print(usage)}
    else if args==["installation-info"] {try printJSON(["bundleID":Bundle.main.bundleIdentifier ?? "","loginStatus":SMAppService.mainApp.status.rawValue])}
    else if args==["unregister-login"] {
        guard let identifier=Bundle.main.bundleIdentifier,["com.fengyu.chenglu","com.fengyu.chenglu.qa"].contains(identifier) else{throw ChengluError.message("请从所选澄路客户端的应用包执行登录项清理。")}
        if SMAppService.mainApp.status != .notRegistered{try SMAppService.mainApp.unregister()}
        guard SMAppService.mainApp.status == .notRegistered else{throw ChengluError.message("登录项仍未移除，请检查系统设置后重试。")}
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests();UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        try printJSON(["bundleID":identifier,"loginRemoved":true])
    }
    else if args.count==1,["status","doctor","deep-check-status","time-check"].contains(args[0]) {try printJSON(GuardIPC.request(["action":args[0]]))}
    else if args==["preactivate"] {try ensureInstalled();try control(["action":"preactivate"])}
    else if args.count==1,["resume","block","stop","deep-check","wifi-login","time-sync"].contains(args[0]) {try control(["action":args[0]])}
    else if args.count==2,args[0]=="pause",let minutes=Int(args[1]),[10,30,60].contains(minutes) {try control(["action":"pause","minutes":minutes])}
    else if args.count==2,args[0]=="select" {let segment=ConfigFactory.choice.addingPercentEncoding(withAllowedCharacters:.urlPathAllowed.subtracting(CharacterSet(charactersIn:"/?#%")))!;try printJSON(GuardIPC.request(["action":"engine","path":"/proxies/"+segment,"method":"PUT","body":["name":args[1]]]))}
    else if args.count==1,["install-service","recover","uninstall-service","quit-service"].contains(args[0]) {try authorize([args[0]=="quit-service" ? "quit-guard" : args[0]=="recover" ? "rescue-guard" : args[0]=="install-service" ? "install-guard" : "uninstall-guard",String(getuid())])}
    else if args.count==2,args[0]=="connect" {
        let data=try Data(contentsOf:URL(fileURLWithPath:args[1])),nodes=try NodePolicy.sanitize(data)
        try ensureInstalled()
        var options=GuardOptions();options.label="命令行出口"
        let raw=try JSONSerialization.jsonObject(with:JSONEncoder().encode(options))
        try control(["action":"start","provider":["proxies":nodes],"options":raw])
    }else{throw ChengluError.message(usage)}
}catch{FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8));exit(1)}
