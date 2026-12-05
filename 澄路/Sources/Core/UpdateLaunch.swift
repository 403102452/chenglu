import Foundation
import Darwin

@_silgen_name("proc_pidpath") private func update_proc_pidpath(_ pid:Int32,_ buffer:UnsafeMutableRawPointer,_ size:UInt32)->Int32
@_silgen_name("proc_listallpids") private func update_proc_listallpids(_ buffer:UnsafeMutableRawPointer?,_ size:Int32)->Int32

enum UpdateLaunch {
    static func needsStartupHold(app:URL=Bundle.main.bundleURL)->Bool {
        guard let key=try? key(in:app),let tx=try? UpdateTransaction(target:app,publicKey:key) else{return false}
        do {guard let receipt=try tx.status() else{return false};return ["installing","installed","rollbackPending"].contains(receipt.phase)}catch{return true}
    }
    static func canonical(_ path:String)->String {URL(fileURLWithPath:path).resolvingSymlinksInPath().standardizedFileURL.path}
    static func processPath(_ pid:Int32)->String? {
        var buffer=[CChar](repeating:0,count:4096)
        guard update_proc_pidpath(pid,&buffer,UInt32(buffer.count))>0 else{return nil}
        return canonical(String(cString:buffer))
    }
    static func key(in app:URL)throws->Data {
        let text=try String(contentsOf:app.appendingPathComponent("Contents/Resources/update-public-key.b64"),encoding:.utf8)
        guard let key=Data(base64Encoded:text.trimmingCharacters(in:.whitespacesAndNewlines)),key.count==32 else{throw ChengluError.message("应用更新公钥缺失。")};return key
    }
    static func requireIdle(_ app:URL,excluding:Set<Int32>=[])throws {
        guard !FileManager.default.fileExists(atPath:"/Library/LaunchDaemons/com.fengyu.chenglu.daemon.plist") else{throw ChengluError.message("请先断开连接并卸载网络防护后台，再安装更新；账户和配置会保留。")}
        let check=Process();check.executableURL=URL(fileURLWithPath:"/bin/launchctl");check.arguments=["print","system/com.fengyu.chenglu.daemon"]
        check.standardInput=FileHandle.nullDevice;check.standardOutput=FileHandle.nullDevice;check.standardError=FileHandle.nullDevice
        try check.run();let deadline=CaptivePolicy.continuousSeconds()+5
        while check.isRunning && CaptivePolicy.continuousSeconds()<deadline{Thread.sleep(forTimeInterval:0.02)}
        if check.isRunning{check.terminate();Thread.sleep(forTimeInterval:0.1);if check.isRunning{kill(check.processIdentifier,SIGKILL)};check.waitUntilExit();throw ChengluError.message("无法确认网络后台已停止。")}
        check.waitUntilExit();guard check.terminationStatus != 0 else{throw ChengluError.message("网络防护后台仍在运行，不能替换客户端。")}
        try requireNoProcesses(app,excluding:excluding)
    }
    static func requireNoProcesses(_ app:URL,excluding:Set<Int32>=[])throws {
        let capacity=Int(update_proc_listallpids(nil,0))+256
        guard capacity>256,capacity<100_000 else{throw ChengluError.message("无法检查运行中的应用。")}
        var pids=[Int32](repeating:0,count:capacity)
        let count=Int(update_proc_listallpids(&pids,Int32(capacity*MemoryLayout<Int32>.size)))
        guard count>0,count<capacity else{throw ChengluError.message("进程列表在检查期间发生变化，请重试。")}
        let prefix=canonical(app.path)+"/Contents/"
        for pid in pids.prefix(count) where pid>0 && pid != getpid() && !excluding.contains(pid) {
            if let path=processPath(pid),path.hasPrefix(prefix){throw ChengluError.message("此应用还有界面或后台进程运行，请正常退出该实例后更新。未停止其他进程。")}
        }
    }
    static func acknowledgeLaunch(app:URL=Bundle.main.bundleURL)throws {
        let args=CommandLine.arguments
        guard let index=args.firstIndex(of:"--chenglu-update-ack"),index+1<args.count else{return}
        let token=args[index+1],transaction=try UpdateTransaction(target:app,publicKey:key(in:app))
        let parent=processPath(getppid()),allowed=[app.appendingPathComponent("Contents/MacOS/ChengluUpdater"),transaction.directory.appendingPathComponent("previous.app/Contents/MacOS/ChengluUpdater")].map{canonical($0.path)}
        guard let parent,allowed.contains(parent),let receipt=try transaction.status(),receipt.phase=="installed",Bundle.main.bundleIdentifier==receipt.next.bundleID,Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String==String(receipt.next.build) else{throw ChengluError.message("无法确认本次更新启动的来源。")}
        try transaction.writeSignal("ack",token:token,value:["pid":String(getpid()),"build":String(receipt.next.build)])
    }
}
