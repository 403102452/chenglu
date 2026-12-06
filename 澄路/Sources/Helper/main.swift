import Foundation
import SystemConfiguration
import Darwin

var stopping = false

func watchdog(_ args: [String]) throws {
    guard args.count == 5, let parent = Int32(args[1]), parent == getppid(), (getuid() != 0 || (args[0]=="screening-watch" && getgid()==PFPolicy.screeningGID && args[2]==GuardPaths.engine.path && URL(fileURLWithPath:args[3]).resolvingSymlinksInPath().path.hasPrefix(ProtectedScreeningWorker.folder.path+"/screening-") && args[4]==args[3]+"/config.json")) else {
        throw ChengluError.message("无法确认启动此连接的用户进程。")
    }
    let engine = Process()
    engine.executableURL = URL(fileURLWithPath: args[2])
    engine.arguments = ["-d", args[3], "-f", args[4]]
    engine.standardOutput = FileHandle.nullDevice; engine.standardError = FileHandle.nullDevice
    signal(SIGTERM) { _ in stopping = true }; signal(SIGINT) { _ in stopping = true }
    try engine.run()
    while engine.isRunning && !stopping && getppid() == parent { Thread.sleep(forTimeInterval: 0.2) }
    if engine.isRunning {
        engine.terminate()
        let end = Date().addingTimeInterval(3)
        while engine.isRunning && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        if engine.isRunning { kill(engine.processIdentifier, SIGKILL) }
    }
    engine.waitUntilExit()
    if !stopping && getppid() == parent { exit(engine.terminationStatus == 0 ? 1 : engine.terminationStatus) }
}

func rootDirectory() throws -> URL {
    let fm = FileManager.default
    let directory = URL(fileURLWithPath: "/Library/Application Support/Chenglu")
    if fm.fileExists(atPath: directory.path) {
        let attrs = try fm.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory, (attrs[.ownerAccountID] as? NSNumber)?.intValue == 0 else {
            throw ChengluError.message("网络备份目录所有权异常，请检查后再试。")
        }
    } else { try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    return directory
}

func updateProxy(action: String, uid: uid_t, port: Int) throws {
    guard geteuid() == 0 else { throw ChengluError.message("修改系统代理需要 macOS 管理员授权。") }
    var consoleUID: uid_t = 0; var consoleGID: gid_t = 0
    _ = SCDynamicStoreCopyConsoleUser(nil, &consoleUID, &consoleGID)
    guard consoleUID == uid, uid > 0 else { throw ChengluError.message("仅当前登录 Mac 的用户可以调整代理。") }
    let file = try rootDirectory().appendingPathComponent("proxy-\(uid).plist")
    let fm = FileManager.default
    guard let prefs = SCPreferencesCreate(nil, "Chenglu network preferences" as CFString, nil), SCPreferencesLock(prefs, true) else {
        throw ChengluError.message("系统网络设置正忙，请稍后再试。")
    }
    defer { SCPreferencesUnlock(prefs) }
    let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] ?? []
    var protocols: [String: SCNetworkProtocol] = [:]
    for service in services where SCNetworkServiceGetEnabled(service) {
        guard let proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies),
              let interface = SCNetworkServiceGetInterface(service),
              let type = SCNetworkInterfaceGetInterfaceType(interface) as String?,
              [kSCNetworkInterfaceTypeEthernet as String, kSCNetworkInterfaceTypeIEEE80211 as String].contains(type) else { continue }
        guard let identifier = SCNetworkServiceGetServiceID(service) else { continue }
        let id = identifier as String
        protocols[id] = proto
    }
    if action == "enable" {
        guard (1024...65535).contains(port) else { throw ChengluError.message("代理端口不合法。") }
        guard !fm.fileExists(atPath: file.path) else { throw ChengluError.message("还有一份上次连接的网络备份。请先点击“恢复网络”，再连接。") }
        guard !protocols.isEmpty else { throw ChengluError.message("没有可设置代理的 Wi-Fi 或以太网服务。") }
        var saved: [String: Any] = [:]
        for (id, proto) in protocols {
            let original = SCNetworkProtocolGetConfiguration(proto) as? [String: Any] ?? [:]
            let applied = ProxyPlan.enabled(original: original, port: port)
            saved[id] = ["original": original, "applied": applied]
        }
        let backup: [String: Any] = ["version": 1, "uid": uid, "port": port, "services": saved, "date": Date()]
        let data = try PropertyListSerialization.data(fromPropertyList: backup, format: .binary, options: 0)
        try data.write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        var success = true
        for (id, proto) in protocols {
            let pair = saved[id] as! [String: Any]
            if !SCNetworkProtocolSetConfiguration(proto, (pair["applied"] as! CFDictionary)) { success = false; break }
        }
        if success { success = SCPreferencesCommitChanges(prefs) && SCPreferencesApplyChanges(prefs) }
        if !success {
            var rolledBack = true
            for (id, proto) in protocols {
                let pair = saved[id] as! [String: Any]
                if !SCNetworkProtocolSetConfiguration(proto, (pair["original"] as! CFDictionary)) { rolledBack = false }
            }
            if rolledBack { rolledBack = SCPreferencesCommitChanges(prefs) && SCPreferencesApplyChanges(prefs) }
            if rolledBack { try? fm.removeItem(at: file) }
            throw ChengluError.message(rolledBack ? "系统代理未能启用，已还原原设置。" : "系统代理修改未完成，备份已保留，请使用网络恢复工具。")
        }
        print("系统代理已开启，原设置已备份。")
    } else {
        guard fm.fileExists(atPath: file.path) else { print("没有需要恢复的澄路网络备份。") ; return }
        let attrs = try fm.attributesOfItem(atPath: file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular, (attrs[.ownerAccountID] as? NSNumber)?.intValue == 0 else {
            throw ChengluError.message("网络备份权限不正确，已停止恢复。")
        }
        let data = try Data(contentsOf: file)
        guard let backup = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              (backup["uid"] as? NSNumber)?.uint32Value == uid,
              (backup["version"] as? NSNumber)?.intValue == 1,let savedPort=(backup["port"] as? NSNumber)?.intValue,
              let saved = backup["services"] as? [String: [String: Any]] else {
            throw ChengluError.message("网络备份无法读取，未修改系统设置。")
        }
        // 恢复也覆盖目前被停用但仍存在的网络服务，以免下次启用时残留。
        for service in services {
            guard let proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies) else { continue }
            if let identifier = SCNetworkServiceGetServiceID(service) { protocols[identifier as String] = proto }
        }
        let current=protocols.mapValues{SCNetworkProtocolGetConfiguration($0) as? [String:Any] ?? [:]}
        let expected=try ProxyRecoveryPolicy.restoration(saved:saved,current:current,port:savedPort)
        for (id, restored) in expected {
            guard let proto=protocols[id] else{throw ChengluError.message("网络服务已变化，代理备份保留。")}
            guard SCNetworkProtocolSetConfiguration(proto, restored as CFDictionary) else { throw ChengluError.message("某个网络服务恢复失败，备份已保留。") }
        }
        guard SCPreferencesCommitChanges(prefs), SCPreferencesApplyChanges(prefs) else { throw ChengluError.message("系统网络恢复未完成，备份已保留。") }
        guard let verification=SCPreferencesCreate(nil,"Chenglu proxy restore verification" as CFString,nil),let readServices=SCNetworkServiceCopyAll(verification) as? [SCNetworkService] else{throw ChengluError.message("无法读回系统代理，备份已保留。")}
        var actual=[String:[String:Any]]()
        for service in readServices {
            if let id=SCNetworkServiceGetServiceID(service) as String?,let proto=SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies){actual[id]=SCNetworkProtocolGetConfiguration(proto) as? [String:Any] ?? [:]}
        }
        try ProxyRecoveryPolicy.verify(expected:expected,actual:actual)
        try fm.removeItem(at: file)
        print("已恢复澄路接管前的代理设置。后续被其他软件修改的项目已保留。")
    }
}

do {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["service"] { try GuardService().run() }
    else if args.count==3,args[0]=="bootstrap-resolve" {try GuardInstall.bootstrapResolve(host:args[1],interface:args[2])}
    else if args == ["core-launch"] { try GuardInstall.coreLaunch() }
    else if args.count == 2, args[0] == "install-guard",let uid=UInt32(args[1]) {try GuardInstall.install(uid:uid)}
    else if args.count == 3, args[0] == "guard-control",let uid=UInt32(args[1]) {try GuardInstall.control(uid:uid,path:args[2])}
    else if args.count == 3, args[0] == "prepare-guard-control",let uid=UInt32(args[1]) {try GuardInstall.prepareAndControl(uid:uid,path:args[2])}
    else if args.count == 2, args[0] == "rescue-guard",let uid=UInt32(args[1]) {try GuardInstall.rescue(uid:uid)}
    else if args.count == 2, args[0] == "quit-guard",let uid=UInt32(args[1]) {try GuardInstall.quit(uid:uid)}
    else if args.count == 2, args[0] == "uninstall-guard",let uid=UInt32(args[1]) {try GuardInstall.uninstall(uid:uid)}
    else if args == ["website-fetch"] {try WebsiteBootstrapWorker.run()}
    else if args == ["website-activate-worker"] {try WebsiteBootstrapWorker.run(activation:true)}
    else if args == ["screening-worker"] {Task { @MainActor in do{try await ProtectedScreeningWorker.run();exit(0)}catch{exit(1)}};dispatchMain()}
    else if ["watch","screening-watch"].contains(args.first ?? "") { try watchdog(args) }
    else if args.count >= 2, ["enable", "restore"].contains(args[0]), let uid = UInt32(args[1]) {
        try updateProxy(action: args[0], uid: uid, port: args.count > 2 ? Int(args[2]) ?? 0 : 0)
    } else { throw ChengluError.message("用法：ChengluHelper enable <uid> <port> | restore <uid>") }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1)
}
