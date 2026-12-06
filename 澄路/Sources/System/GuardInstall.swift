import Foundation
import CryptoKit
import Darwin

enum GuardInstall {
    static func requireAdmin(_ uid:UInt32)throws {guard geteuid()==0,uid>0,uid==NetworkSystem.consoleUID else{throw ChengluError.message("安装或更改防护服务需要当前用户的管理员授权。")}}
    static func install(uid:UInt32)throws {
        try requireAdmin(uid)
        let executable=URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath()
        let bundle=executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let engine=bundle.appendingPathComponent("Contents/Resources/mihomo")
        _ = try SystemCommand.checked("/usr/bin/codesign",["--verify","--deep","--strict",bundle.path])
        let transaction=try installer()
        let helperBytes=try sourceData(executable),engineBytes=try sourceData(engine)
        try transaction.install(helper:helperBytes,engine:engineBytes,launchPlist:PropertyListSerialization.data(fromPropertyList:registration(helper:GuardPaths.helper.path),format:.xml,options:0)) {
            try requireInactive();try validateRegistration()
            let marker=GuardPaths.root.appendingPathComponent("installed-version")
            if let data=try rootData(marker) {
                let version=String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
                guard version.range(of:#"^\d{1,5}\.\d{1,5}\.\d{1,5}$"#,options:.regularExpression) != nil else{throw ChengluError.message("已安装版本记录损坏，未覆盖。")}
                guard version.compare(GuardPaths.version,options:.numeric) != .orderedDescending else{throw ChengluError.message("已安装的后台版本更新，拒绝降级。")}
            }
        }
        // Installation is already administrator-authorized. Pin the exact app
        // code identity, after the new daemon passed its transactional checks.
        if Bundle(url:bundle)?.bundleIdentifier=="com.fengyu.chenglu" {
            let grant=try PreactivationGrant(uid:uid,codeHash:PreactivationAuthorization.installedAppHash(bundle))
            try GuardPaths.write(JSONEncoder().encode(grant),to:GuardPaths.root.appendingPathComponent("preactivation-client.json"))
            try GuardPaths.write(JSONEncoder().encode(grant),to:GuardPaths.root.appendingPathComponent("routine-client.json"))
        }
        print("系统服务已安装并通过启动确认。")
    }
    private static func registration(helper:String)->[String:Any] {["Label":"com.fengyu.chenglu.daemon","ProgramArguments":[helper,"service"],"UserName":"root","GroupName":"wheel","RunAtLoad":true,"KeepAlive":true,"ThrottleInterval":10,"ProcessType":"Background","Umask":63,"StandardOutPath":"/dev/null","StandardErrorPath":"/dev/null"]}
    private static func sourceData(_ url:URL)throws->Data {
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法读取安装源。")};defer{close(fd)}
        var st=stat();guard fstat(fd,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,st.st_size>0,st.st_size<=256*1024*1024 else{throw ChengluError.message("安装源不是普通组件文件。")}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        let data=try file.readToEnd() ?? Data();guard data.count==st.st_size else{throw ChengluError.message("安装源读取不完整。")};return data
    }
    private static func rootData(_ url:URL)throws->Data? {
        var st=stat();guard lstat(url.path,&st)==0 else{if errno==ENOENT{return nil};throw ChengluError.message("无法读取系统服务记录。")}
        guard (st.st_mode&S_IFMT)==S_IFREG,st.st_uid==0,st.st_nlink==1,st.st_mode&0o7022==0,st.st_size>=0,st.st_size<=4*1024*1024 else{throw ChengluError.message("系统服务记录归属或类型不正确。")}
        return try Data(contentsOf:url)
    }
    private static func requireInactive()throws {
        if let current=try? GuardIPC.request(["action":"status"],timeoutSeconds:1) {guard current["phase"] as? String=="idle" else{throw ChengluError.message("请先彻底停止防护，再安装或恢复后台版本。")}}
        if let bytes=try rootData(GuardPaths.journal) {let saved=try JSONDecoder().decode(GuardJournal.self,from:bytes);guard saved.desired=="idle" else{throw ChengluError.message("恢复记录仍有活动防护，请先恢复网络，未替换后台。")}}
    }
    private static func validateRegistration()throws {
        let present=try registered()
        guard let bytes=try rootData(GuardPaths.launchPlist) else{guard !present else{throw ChengluError.message("已有同名后台但没有可确认的启动项，未停止它。")};return}
        guard let plist=try PropertyListSerialization.propertyList(from:bytes,format:nil) as? [String:Any],let args=plist["ProgramArguments"] as? [String],args.count==2 else{throw ChengluError.message("已有服务启动项格式不正确。")}
        let path=URL(fileURLWithPath:args[0]),version=path.deletingLastPathComponent().lastPathComponent
        guard version.range(of:#"^\d{1,5}\.\d{1,5}\.\d{1,5}$"#,options:.regularExpression) != nil,path==GuardPaths.versions.appendingPathComponent(version+"/ChengluHelper"),NSDictionary(dictionary:plist).isEqual(to:registration(helper:path.path)) else{throw ChengluError.message("同名启动项不属于澄路的已知配置，未覆盖。")}
    }
    private static func installer()throws->ServiceInstallTransaction {
        for folder in [GuardPaths.root.deletingLastPathComponent(),GuardPaths.root,GuardPaths.versions,GuardPaths.installed,GuardPaths.runtime] {try GuardPaths.ensureRootDirectory(folder)}
        return try ServiceInstallTransaction(layout:ServiceInstallLayout(root:GuardPaths.root,launchPlist:GuardPaths.launchPlist,version:GuardPaths.version),effects:ServiceInstallEffects(
            registered:{try registered()},
            stop:{try requireInactive();try stopDaemon()},
            start:{try validateRegistration();_ = try SystemCommand.checked("/bin/launchctl",["bootstrap","system",GuardPaths.launchPlist.path])},
            healthy:{expected in
                let deadline=CaptivePolicy.continuousSeconds()+8
                var lastFailure="尚未收到后台响应"
                repeat {
                    do {
                        let value=try GuardIPC.request(["action":expected==nil ? "status":"installation-status"],timeoutSeconds:1)
                        if value["phase"] as? String=="idle",expected==nil || (value["desired"] as? String=="idle" && value["serviceExecutableDigest"] as? String==expected) {return true}
                        lastFailure=value["phase"] as? String=="idle" ? "后台组件摘要与安装源不一致":"后台尚未进入空闲状态"
                    }catch{lastFailure=error.localizedDescription}
                    Thread.sleep(forTimeInterval:0.1)
                }while CaptivePolicy.continuousSeconds()<deadline
                throw ChengluError.message("新服务启动确认失败："+lastFailure)
            }))
    }
    private static func serialized<T>(uid:UInt32,_ body:()throws->T)throws->T {
        try requireAdmin(uid)
        guard FileManager.default.fileExists(atPath:GuardPaths.root.path) else{return try body()}
        return try installer().withReadyState(body)
    }
    static func readUserPayload(_ path:String,uid:UInt32)throws->[String:Any] {
        let fd=open(path,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw ChengluError.message("无法打开操作请求。")};defer{close(fd)}
        var st=stat();guard fstat(fd,&st)==0,(st.st_mode & S_IFMT)==S_IFREG,st.st_uid==uid,st.st_nlink==1,st.st_size>0,st.st_size<=Int64(GuardIPC.maximum) else{throw ChengluError.message("操作请求的归属、类型或大小不正确。")}
        let data=try GuardIPC.readExactly(fd,Int(st.st_size));guard let object=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw ChengluError.message("操作请求不是JSON对象。")};return object
    }
    static func prepareAndControl(uid:UInt32,path:String)throws {
        try requireAdmin(uid)
        let payload = try readUserPayload(path,uid:uid)
        let executable=URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath()
        let engine=executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/mihomo")
        let identity=try ServiceComponentIdentity(helperURL:executable,engineURL:engine)
        try ServiceControlPreparation.run(identity:identity,status:{try? GuardIPC.request(["action":"status"])},install:{try install(uid:uid)},control:{try control(uid:uid,path:path)})
        if ["start","switch"].contains(payload["action"] as? String ?? ""),payload["connectionFollowup"] as? Bool==true {
            let result=ConnectionFollowup.run(uid:uid,deepCheck:payload["automaticDeepCheck"] as? Bool==true,request:{try GuardIPC.request($0)},lookup:{port,ip in
                let args=["--silent","--show-error","--fail","--max-time","12","--max-filesize","65536","--noproxy","","--proxy","http://127.0.0.1:\(port)","https://ipwho.is/?fields=success,ip,timezone.id"]
                let raw=try SystemCommand.checked("/usr/bin/curl",args,timeout:15)
                return try ExitTimezone.parseLookup(Data(raw.utf8),expectedIP:ip)
            })
            print("CHENGLU_FOLLOWUP:"+(try JSONSerialization.data(withJSONObject:result)).base64EncodedString())
        }
    }
    static func control(uid:UInt32,path:String)throws {
        try serialized(uid:uid){try controlUnlocked(uid:uid,path:path)}
    }
    private static func controlUnlocked(uid:UInt32,path:String)throws {
        try requireAdmin(uid);var request=try readUserPayload(path,uid:uid);request["uid"]=uid
        let action=request["action"] as? String ?? ""
        guard ["website-config","website-activate","proxy-clean","proxy-undo","screening-start","start","switch","pause","wifi-login","resume","stop","restore","block","preactivate","timezone","timezone-restore","time-sync","deep-check"].contains(action) else{throw ChengluError.message("不允许此管理操作。")}
        if (try? GuardIPC.request(["action":"status"]))==nil {
            guard FileManager.default.fileExists(atPath:GuardPaths.launchPlist.path) else{throw ChengluError.message("请先安装系统防护服务。")}
            _ = try? SystemCommand.run("/bin/launchctl",["bootstrap","system",GuardPaths.launchPlist.path]);_ = try? SystemCommand.run("/bin/launchctl",["kickstart","system/com.fengyu.chenglu.daemon"])
            Thread.sleep(forTimeInterval:0.3)
        }
        _ = try GuardIPC.request(request)
        print("系统防护操作已完成。")
    }
    private static func registered()throws->Bool {
        let label="com.fengyu.chenglu.daemon",result=try SystemCommand.run("/bin/launchctl",["print","system/"+label])
        return try LaunchServicePresence.registered(code:result.code,output:result.output,label:label)
    }
    static func stopDaemon()throws {
        if try registered(){_ = try SystemCommand.checked("/bin/launchctl",["bootout","system/com.fengyu.chenglu.daemon"])}
        guard try !registered() else{throw ChengluError.message("后台仍在运行，未开始离线恢复。")}
        // launchd bootout terminates its service before returning. A live endpoint
        // would indicate another instance: never race its network writes.
        guard (try? GuardIPC.request(["action":"status"],timeoutSeconds:1))==nil else{throw ChengluError.message("后台通信仍有效，未进行并行恢复。")}
    }
    static func rescue(uid:UInt32)throws {
        try serialized(uid:uid){try rescueUnlocked(uid:uid)}
    }
    private static func rescueUnlocked(uid:UInt32)throws {
        try requireAdmin(uid)
        guard FileManager.default.fileExists(atPath:GuardPaths.root.path) else{print("没有系统防护恢复记录。");return}
        try stopDaemon()
        try GuardService().emergencyRestore(uid:uid)
        if FileManager.default.fileExists(atPath:GuardIPC.path){try FileManager.default.removeItem(atPath:GuardIPC.path)}
        // Re-register only after all owned settings have been restored.
        if FileManager.default.fileExists(atPath:GuardPaths.launchPlist.path){_ = try SystemCommand.checked("/bin/launchctl",["bootstrap","system",GuardPaths.launchPlist.path])}
        print("系统防护网络设置已恢复。")
    }
    static func quit(uid:UInt32)throws {
        try serialized(uid:uid){try quitUnlocked(uid:uid)}
    }
    private static func quitUnlocked(uid:UInt32)throws {
        try requireAdmin(uid)
        guard FileManager.default.fileExists(atPath:GuardPaths.root.path) else{return}
        try stopDaemon()
        try GuardService().emergencyRestore(uid:uid)
        if FileManager.default.fileExists(atPath:GuardIPC.path) {
            let attrs=try FileManager.default.attributesOfItem(atPath:GuardIPC.path)
            guard attrs[.type] as? FileAttributeType == .typeSocket,(attrs[.ownerAccountID] as? NSNumber)?.intValue==0 else{throw ChengluError.message("后台通信路径类型异常，未清理。")}
            try FileManager.default.removeItem(atPath:GuardIPC.path)
        }
        print("已恢复网络并停止系统后台；下次连接可重新启动。")
    }
    static func uninstall(uid:UInt32)throws {
        try serialized(uid:uid){try uninstallUnlocked(uid:uid)}
    }
    private static func uninstallUnlocked(uid:UInt32)throws {
        try requireAdmin(uid)
        let fm=FileManager.default
        var offline:GuardService?
        func socketPresent()throws->Bool {
            var st=stat();guard lstat(GuardIPC.path,&st)==0 else{if errno==ENOENT{return false};throw ChengluError.message("无法确认后台通信路径，未清理。")}
            guard (st.st_mode&S_IFMT)==S_IFSOCK,st.st_uid==0 else{throw ChengluError.message("后台通信路径归属或类型不正确，未清理。")};return true
        }
        try ServiceRemoval(
            validate:{try validateRegistration();_ = try socketPresent();if fm.fileExists(atPath:GuardPaths.root.path){try GuardPaths.ensureRootDirectory(GuardPaths.root)}},
            stop:{try stopDaemon()},
            restore:{if fm.fileExists(atPath:GuardPaths.root.path){offline=try GuardService();try offline!.emergencyRestore(uid:uid)}},
            verifyRestored:{if let offline{try offline.verifyRemovalReady()}else{try NetworkSystem.verifyNoOwnedFirewall()}},
            removeRegistration:{if fm.fileExists(atPath:GuardPaths.launchPlist.path){try fm.removeItem(at:GuardPaths.launchPlist)}},
            removeSocket:{if try socketPresent(){try fm.removeItem(atPath:GuardIPC.path)}},
            removeFiles:{if fm.fileExists(atPath:GuardPaths.root.path){try fm.removeItem(at:GuardPaths.root)}},
            verifyRemoved:{
                guard !fm.fileExists(atPath:GuardPaths.root.path),!fm.fileExists(atPath:GuardPaths.launchPlist.path),try !socketPresent(),try !registered() else{throw ChengluError.message("系统后台清理尚未完成，请保留恢复工具并重试。")}
            }).run()
        print("已恢复网络并卸载澄路系统服务。")
    }
    static func bootstrapResolve(host:String,interface:String)throws -> Never {
        guard getuid()==0,geteuid()==0 else{throw ChengluError.message("启动解析只允许系统服务调用。")}
        let arguments=["/usr/bin/curl"] + (try BootstrapResolverPolicy.arguments(host:host,interface:interface))
        guard getgrgid(PFPolicy.engineGID)==nil else{throw ChengluError.message("解析进程组已被占用。")}
        var group=gid_t(PFPolicy.engineGID)
        guard setgroups(1,&group)==0,setgid(group)==0,getgid()==group,getegid()==group else{throw ChengluError.message("无法建立受限解析身份。")}
        let limit=min(Int(getdtablesize()),65536);if limit>3{for fd in 3..<limit{close(Int32(fd))}}
        let strings=arguments.map{strdup($0)}+[nil]
        strings.withUnsafeBufferPointer{buffer in _ = execv("/usr/bin/curl",buffer.baseAddress!)}
        throw ChengluError.message("受限解析程序无法启动。")
    }
    static func coreLaunch()throws -> Never {
        guard getuid()==0,geteuid()==0 else{throw ChengluError.message("内核启动需要系统服务权限。")}
        guard getgrgid(PFPolicy.engineGID)==nil else{throw ChengluError.message("内核组标识已被占用。")}
        var group=gid_t(PFPolicy.engineGID)
        guard setgroups(1,&group)==0,setgid(group)==0,getgid()==group,getegid()==group else{throw ChengluError.message("不能建立内核专用流量身份。")}
        // The root engine must not inherit another component's network sockets.
        let limit=min(Int(getdtablesize()),65536);if limit>3{for fd in 3..<limit{close(Int32(fd))}}
        let arguments=[GuardPaths.engine.path,"-d",GuardPaths.runtime.path,"-f",GuardPaths.runtime.appendingPathComponent("guard.json").path]
        let strings=arguments.map{strdup($0)}+[nil]
        strings.withUnsafeBufferPointer{ buffer in _ = execv(GuardPaths.engine.path,buffer.baseAddress!) }
        throw ChengluError.message("无法执行已安装的防护内核。")
    }
}
