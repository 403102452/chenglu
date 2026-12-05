import Foundation
import Darwin
import Security

@_silgen_name("proc_pidinfo") private func managed_pidinfo(_ pid:Int32,_ flavor:Int32,_ arg:UInt64,_ buffer:UnsafeMutableRawPointer,_ size:Int32)->Int32
@_silgen_name("proc_listallpids") private func managed_listpids(_ buffer:UnsafeMutableRawPointer?,_ size:Int32)->Int32

// Apple's proc_bsdinfowithuniqid ABI (flavor 18). Unsupported layouts fail closed.
// https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc_info_private.h
private struct ManagedUniqueInfo {
    var uuid=uuid_t(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    var unique:UInt64=0, parentUnique:UInt64=0
    var version:Int32=0, parentVersion:Int32=0
    var reserved1:UInt64=0, reserved2:UInt64=0
}
private struct ManagedBSDInfo {var bsd=proc_bsdinfo();var unique=ManagedUniqueInfo()}

struct ManagedProcess:Identifiable,Equatable {
    let pid:Int32
    let uid:UInt32
    let unique:UInt64
    let version:Int32
    let startedSeconds:UInt64
    let startedMicroseconds:UInt64
    let executable:String
    let kind:String
    let script:String?
    var id:String {"\(pid):\(unique):\(version)"}
    var startedAt:Date {Date(timeIntervalSince1970:Double(startedSeconds)+Double(startedMicroseconds)/1_000_000)}
}

enum ManagedProcesses {
    enum RunningState {case running,ended,unknown}
    typealias SignalFunction = @convention(c) (UnsafeMutablePointer<audit_token_t>?,Int32)->Int32
    static var signalFunction:SignalFunction? {
        guard let symbol=dlsym(UnsafeMutableRawPointer(bitPattern:-2),"proc_signal_with_audittoken") else{return nil}
        return unsafeBitCast(symbol,to:SignalFunction.self)
    }
    static func info(_ pid:Int32)throws->ManagedProcess {
        guard pid>1,MemoryLayout<ManagedBSDInfo>.size==192 else{throw ChengluError.message("系统进程身份接口不可用。")}
        var value=ManagedBSDInfo()
        guard managed_pidinfo(pid,18,0,&value,192)==192 else{throw ChengluError.message("进程已退出，或系统不允许读取身份。")}
        let b=value.bsd,u=value.unique
        guard b.pbi_pid==UInt32(pid),b.pbi_uid==getuid(),b.pbi_ruid==getuid(),u.unique>0,u.version>0,b.pbi_status != 5,
              let path=UpdateLaunch.processPath(pid) else{throw ChengluError.message("无法确认当前用户的运行进程。")}
        return ManagedProcess(pid:pid,uid:b.pbi_uid,unique:u.unique,version:u.version,startedSeconds:b.pbi_start_tvsec,startedMicroseconds:b.pbi_start_tvusec,executable:path,kind:"",script:nil)
    }
    static func anthropicSigned(_ executable:String)->Bool {
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath:executable) as CFURL,[],&code)==errSecSuccess,let code,SecStaticCodeCheckValidity(code,[],nil)==errSecSuccess else{return false}
        var raw:CFDictionary?
        guard SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&raw)==errSecSuccess,let info=raw as? [String:Any] else{return false}
        return info[kSecCodeInfoTeamIdentifier as String] as? String=="Q6L2SF6YDW"
    }
    static func classify(executable:String,arguments:[String],home:String=FileManager.default.homeDirectoryForCurrentUser.path)->(String,String?)? {
        let url=URL(fileURLWithPath:executable),parts=url.pathComponents
        let name=url.lastPathComponent.lowercased()
        if ["claude cowork","claude cowork helper","cowork","claude-cowork"].contains(name),anthropicSigned(executable){return ("Claude Cowork",nil)}
        if name=="claude",anthropicSigned(executable),!parts.contains("Claude.app"){return ("Claude Code",nil)}
        // Desktop app and its Electron helpers must be inside the actual Claude bundle.
        if let index=parts.firstIndex(of:"Claude.app") {
            let root=NSString.path(withComponents:Array(parts.prefix(index+1)))
            if let data=try? Data(contentsOf:URL(fileURLWithPath:root).appendingPathComponent("Contents/Info.plist")),
               let dict=(try? PropertyListSerialization.propertyList(from:data,format:nil)) as? [String:Any],dict["CFBundleIdentifier"] as? String=="com.anthropic.claudefordesktop" {
                let relative=String(executable.dropFirst(root.count))
                if relative.hasPrefix("/Contents/"),["claude cowork","claude cowork helper","cowork","claude-cowork"].contains(name){return ("Claude Cowork",nil)}
                if relative=="/Contents/MacOS/Claude" || (relative.hasPrefix("/Contents/Frameworks/Claude Helper") && relative.contains(".app/Contents/MacOS/Claude Helper")) {return ("Claude 桌面端",nil)}
            }
        }
        let nativeRoot=URL(fileURLWithPath:home).appendingPathComponent(".local/share/claude/versions").path+"/"
        if executable.hasPrefix(nativeRoot),!String(executable.dropFirst(nativeRoot.count)).contains("/"),url.lastPathComponent.range(of:"^[0-9]+\\.[0-9]+\\.[0-9]+(?:-[A-Za-z0-9.-]+)?$",options:.regularExpression) != nil{return ("Claude Code",nil)}
        // Never interpret shell text, process titles, prompts, or arbitrary node arguments.
        if url.lastPathComponent=="node",arguments.count>=2,arguments[1].hasPrefix("/") {
            let script=URL(fileURLWithPath:arguments[1]).resolvingSymlinksInPath().path
            if script.hasSuffix("/node_modules/@anthropic-ai/claude-code/cli.js"),
               let data=try? Data(contentsOf:URL(fileURLWithPath:script).deletingLastPathComponent().appendingPathComponent("package.json")),data.count<1_048_576,
               let dict=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any],dict["name"] as? String=="@anthropic-ai/claude-code" {return ("Claude Code (Node)",script)}
        }
        return nil
    }
    static func arguments(_ pid:Int32)->[String] {
        var mib:[Int32]=[CTL_KERN,KERN_PROCARGS2,pid],size=0
        guard sysctl(&mib,3,nil,&size,nil,0)==0,size>=8,size<=1_048_576 else{return []}
        var bytes=[UInt8](repeating:0,count:size)
        guard sysctl(&mib,3,&bytes,&size,nil,0)==0,size>=8 else{return []}
        let argc=bytes.withUnsafeBytes{$0.loadUnaligned(as:Int32.self)}
        guard argc>0,argc<65536 else{return []}
        var cursor=4
        while cursor<size && bytes[cursor] != 0{cursor+=1}
        while cursor<size && bytes[cursor]==0{cursor+=1}
        var result:[String]=[]
        // Only argv[0:2] is needed. No prompts, environment, tokens or extra arguments are retained.
        for _ in 0..<min(Int(argc),2) {
            let begin=cursor
            while cursor<size && bytes[cursor] != 0{cursor+=1}
            guard cursor<size else{return []}
            result.append(String(decoding:bytes[begin..<cursor],as:UTF8.self));cursor+=1
        }
        return result
    }
    static func inspect(_ pid:Int32,home:String=FileManager.default.homeDirectoryForCurrentUser.path)throws->ManagedProcess {
        let before=try info(pid)
        guard let (kind,script)=classify(executable:before.executable,arguments:URL(fileURLWithPath:before.executable).lastPathComponent=="node" ? arguments(pid):[],home:home) else{throw ChengluError.message("此进程不是可识别的 Claude / Claude Code。")}
        guard try info(pid)==before else{throw ChengluError.message("进程身份发生变化，请刷新列表。")}
        return ManagedProcess(pid:before.pid,uid:before.uid,unique:before.unique,version:before.version,startedSeconds:before.startedSeconds,startedMicroseconds:before.startedMicroseconds,executable:before.executable,kind:kind,script:script)
    }
    static func list()throws->[ManagedProcess] {
        // Also confirms the ABI is usable; denied inspection is not reported as an empty success.
        _ = try info(getpid())
        let capacity=Int(managed_listpids(nil,0))+256
        guard capacity>256,capacity<100_000 else{throw ChengluError.message("无法读取进程列表。")}
        var pids=[Int32](repeating:0,count:capacity)
        let count=Int(managed_listpids(&pids,Int32(capacity*4)))
        guard count>0,count<capacity else{throw ChengluError.message("进程列表发生变化，请刷新。")}
        return pids.prefix(count).filter{$0>1 && $0 != getpid()}.compactMap{try? inspect($0)}.sorted{($0.kind,$0.pid)<($1.kind,$1.pid)}
    }
    static func validate(_ selected:ManagedProcess,current:ManagedProcess)throws {
        guard selected.pid>1,selected.pid != getpid(),selected.uid==getuid(),selected==current else{throw ChengluError.message("进程已变化或不属于当前用户；未发送退出请求。")}
    }
    static func requestExit(_ selected:ManagedProcess,home:String=FileManager.default.homeDirectoryForCurrentUser.path)throws {
        try validate(selected,current:inspect(selected.pid,home:home))
        guard let send=signalFunction else{throw ChengluError.message("系统不支持按进程身份退出；请在对应应用中退出。")}
        // Kernel compares PID + idversion atomically. No PID-only kill fallback.
        var token=audit_token_t();token.val=(0,selected.uid,0,selected.uid,0,UInt32(selected.pid),0,UInt32(bitPattern:selected.version))
        let result=send(&token,SIGTERM)
        guard result==0 else{throw ChengluError.message("未能请求退出（系统错误 \(result)）；请刷新或在对应应用中退出。")}
    }
    static func state(_ selected:ManagedProcess)->RunningState {
        if let current=try? info(selected.pid) {
            return current.unique==selected.unique && current.version==selected.version && current.executable==selected.executable ? .running:.ended
        }
        guard let send=signalFunction else{return .unknown}
        var token=audit_token_t();token.val=(0,selected.uid,0,selected.uid,0,UInt32(selected.pid),0,UInt32(bitPattern:selected.version))
        let result=send(&token,0)
        return result==ESRCH ? .ended:result==0 ? .running:.unknown
    }
    static func isSameRunning(_ selected:ManagedProcess)->Bool {state(selected) == .running}
}
