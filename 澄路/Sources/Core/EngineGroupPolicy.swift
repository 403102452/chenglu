import Foundation
import Darwin

@_silgen_name("proc_pidpath") private func engine_proc_pidpath(_ pid:Int32,_ buffer:UnsafeMutableRawPointer,_ size:UInt32)->Int32

enum NativeProcessIdentity {
    static func executablePath(_ pid:Int32)->String? {
        var bytes=[UInt8](repeating:0,count:4096)
        guard engine_proc_pidpath(pid,&bytes,UInt32(bytes.count))>0 else{return nil}
        return String(decoding:bytes.prefix{$0 != 0},as:UTF8.self)
    }
    static func canRun(_ pid:Int32)->Bool {
        // kill(pid, 0) succeeds for a zombie on macOS, while proc_pidpath
        // returns ESRCH. Only a fresh kernel snapshot may exempt that process.
        var info=kinfo_proc()
        var size=MemoryLayout<kinfo_proc>.stride
        var mib:[Int32]=[CTL_KERN,KERN_PROC,KERN_PROC_PID,pid]
        if sysctl(&mib,4,&info,&size,nil,0)==0 {
            if size==0{return false}
            if size==MemoryLayout<kinfo_proc>.stride,info.kp_proc.p_pid==pid,Int32(info.kp_proc.p_stat)==SZOMB{return false}
        }
        // Unknown or permission-denied state remains potentially live.
        return kill(pid,0)==0 || errno != ESRCH
    }
}

enum EngineGroupPolicy {
    // ps supplies numeric identity only. Its displayed command is not an
    // authoritative executable path (and may be abbreviated or decorated).
    static func validate(_ rows:String,group:UInt32,ownActive:Bool,expectedPID:Int32?,enginePath:String,
                         executable:(Int32)->String?,exists:(Int32)->Bool)throws {
        for line in rows.split(separator:"\n") {
            let fields=line.split(whereSeparator:{$0.isWhitespace})
            guard fields.count==3,let pid=Int32(fields[0]),let uid=UInt32(fields[1]),let gid=UInt32(fields[2]) else {
                throw ChengluError.message("无法完整读取内核隔离身份，请重试连接。")
            }
            guard gid==group else{continue}
            guard exists(pid) else{continue} // A process can exit after ps took its snapshot.
            let actual=executable(pid)
            if actual==nil,!exists(pid){continue}
            guard ownActive,pid==expectedPID,uid==0,actual==enginePath else {
                let name=actual.map{URL(fileURLWithPath:$0).lastPathComponent} ?? "身份未确认"
                throw ChengluError.message("内核隔离用户组冲突：PID \(pid)（\(name)）未通过当前内核身份校验。防护连接尚未确认，请先恢复网络后重试。")
            }
        }
    }
}
