import Foundation
import Darwin

@_silgen_name("proc_pidpath") private func business_proc_pidpath(_ pid:Int32,_ buffer:UnsafeMutableRawPointer,_ size:UInt32)->Int32

struct BusinessAgent {
    let plan:BusinessAgentPlan
    var domain:String {"gui/\(getuid())"}
    var target:String {domain+"/"+plan.label}
    var sessionFile:URL {plan.folder.appendingPathComponent("background-agent.plist")}
    var loginFile:URL {FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/"+plan.label+".plist")}
    var persistent:Bool {(try? validateFile(loginFile))==true}
    var persistentAllowed:Bool {!["/tmp/","/private/tmp/","/var/folders/","/private/var/folders/"].contains(where:plan.folder.standardizedFileURL.path.hasPrefix)}
    func validateFile(_ url:URL)throws->Bool {try plan.validateFile(url)}
    private func write(_ url:URL)throws {
        let fm=FileManager.default,dir=url.deletingLastPathComponent();var st=stat()
        if lstat(dir.path,&st)==0 {guard (st.st_mode & S_IFMT)==S_IFDIR,st.st_uid==getuid() else{throw ChengluError.message("启动项目录归属不正确。")}}
        else{guard errno==ENOENT else{throw ChengluError.message("无法读取启动项目录。")};try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])}
        _ = try validateFile(url)
        try PropertyListSerialization.data(fromPropertyList:plan.propertyList(),format:.xml,options:0).write(to:url,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
    func registered()async throws->Bool {
        let result=try await Runner.run("/bin/launchctl",["print",target],timeout:5)
        return try LaunchServicePresence.registered(code:result.status,output:result.output,label:plan.label,domain:"user gui: \(getuid())")
    }
    func start()async throws {
        guard getuid() != 0 else{throw ChengluError.message("本机业务后台应以登录用户身份运行。")}
        guard FileManager.default.isExecutableFile(atPath:plan.node.path),FileManager.default.fileExists(atPath:plan.server.path) else{throw ChengluError.message("应用包缺少本机业务运行组件。")}
        let present=try await registered()
        if present {
            guard try validateFile(sessionFile) || validateFile(loginFile) else{throw ChengluError.message("同名后台缺少本实例启动记录，未操作该进程。")}
            let result=try await Runner.run("/bin/launchctl",["kickstart",target],timeout:8)
            guard result.status==0 else{throw ChengluError.message("系统未允许启动业务后台，请检查系统设置中的后台项目。")}
            return
        }
        try write(sessionFile)
        if try validateFile(loginFile){try write(loginFile)}
        let result=try await Runner.run("/bin/launchctl",["bootstrap",domain,sessionFile.path],timeout:10)
        guard result.status==0 else{throw ChengluError.message("业务后台未能注册。请检查系统设置中的登录项与后台项目；不会覆盖系统的禁用设置。")}
    }
    func stop()async throws {
        if try await registered() {
            guard try validateFile(sessionFile) || validateFile(loginFile) else{throw ChengluError.message("该后台的归属无法确认，未停止。")}
            let result=try await Runner.run("/bin/launchctl",["bootout",target],timeout:10)
            guard result.status==0 else{throw ChengluError.message("业务后台未能停止。")}
        }
        // launchd can briefly retain the removing job after a successful bootout.
        // Wait for observed removal; never interpret a command submission as completion.
        let deadline=Date().addingTimeInterval(5)
        while try await registered(){
            guard Date()<deadline else{throw ChengluError.message("业务后台仍登记为运行中。")}
            try await Task.sleep(nanoseconds:100_000_000)
        }
    }
    func setAutostart(_ enabled:Bool)throws {
        if enabled {guard persistentAllowed else{throw ChengluError.message("临时验证目录不能注册登录启动，请使用应用默认数据目录。")};try write(loginFile)}
        else if try validateFile(loginFile){try FileManager.default.removeItem(at:loginFile)}
    }
    func removeSessionFile()throws {if try validateFile(sessionFile){try FileManager.default.removeItem(at:sessionFile)}}
    func listenerPID()async throws->Int32 {
        let result=try await Runner.run("/usr/sbin/lsof",["-nP","-a","-iTCP:\(plan.port)","-sTCP:LISTEN","-Fpu"],timeout:5)
        guard result.status==0,let pid=BusinessAgentPlan.listenerPID(result.output,uid:getuid()),Self.processMatches(pid,node:plan.node) else{throw ChengluError.message("无法确认旧业务监听进程的用户与可执行文件，未停止任何进程。")}
        return pid
    }
    static func processMatches(_ pid:Int32,node:URL)->Bool {
        guard pid>1 else{return false};var buffer=[UInt8](repeating:0,count:4096)
        guard business_proc_pidpath(pid,&buffer,UInt32(buffer.count))>0 else{return false}
        let path=String(decoding:buffer.prefix{$0 != 0},as:UTF8.self)
        return URL(fileURLWithPath:path).resolvingSymlinksInPath()==node.resolvingSymlinksInPath()
    }
}
