import Foundation
import Darwin

var transaction:UpdateTransaction?
var token:String?
var opened:Process?
var replacementStarted=false
func launch(_ app:URL,token:String?=nil)throws->Process {
    let process=Process();process.executableURL=app.appendingPathComponent("Contents/MacOS/Chenglu")
    process.arguments=token.map{["--chenglu-update-ack",$0]} ?? []
    process.standardInput=FileHandle.nullDevice;process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
    // Keep the caller's data-instance selection, but do not propagate test hooks.
    process.environment=ProcessInfo.processInfo.environment.filter{!$0.key.hasPrefix("CHENGLU_TEST_")}
    try process.run();return process
}
func requireIdleForUpdate(_ app:URL,excluding:Set<Int32>=[])throws {
#if CHENGLU_UPDATER_FIXTURE
    // Compile-time-only fixture: never included in release builds. This keeps
    // transaction tests independent of the host's installed network service.
    let parent=app.deletingLastPathComponent(),temporary=UpdateLaunch.canonical(NSTemporaryDirectory())
    guard app.lastPathComponent=="Client.app",parent.lastPathComponent.hasPrefix("chenglu-transaction-"),UpdateLaunch.canonical(parent.deletingLastPathComponent().path)==temporary else{throw ChengluError.message("更新测试仅接受隔离临时应用。")}
    try UpdateLaunch.requireNoProcesses(app,excluding:excluding)
#else
    try UpdateLaunch.requireIdle(app,excluding:excluding)
#endif
}
do {
    guard getuid() != 0 else{throw ChengluError.message("更新程序不以管理员身份运行。")}
    let args=Array(CommandLine.arguments.dropFirst())
    guard args.count>=2,["install","rollback","recover"].contains(args[0]) else{throw ChengluError.message("用法：ChengluUpdater install|rollback|recover 应用路径 [父进程PID 握手UUID]")}
    let app=URL(fileURLWithPath:args[1]).standardizedFileURL
    guard let own=UpdateLaunch.processPath(getpid()) else{throw ChengluError.message("无法确认更新程序位置。")}
    let ownApp=URL(fileURLWithPath:own).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let tx=try UpdateTransaction(target:app,publicKey:UpdateLaunch.key(in:ownApp))
    let expected=UpdateLaunch.canonical(app.appendingPathComponent("Contents/MacOS/ChengluUpdater").path)
    let recoveryHelpers=["previous.app","failed.app"].map{UpdateLaunch.canonical(tx.directory.appendingPathComponent($0+"/Contents/MacOS/ChengluUpdater").path)}
    if own != expected {guard args[0]=="recover",args.count==2,recoveryHelpers.contains(own),try tx.status() != nil else{throw ChengluError.message("更新程序只能更新其所在客户端或该客户端有记录的恢复副本。")}}
    transaction=tx
    let nonce=args.count==4 ? args[3] : UUID().uuidString;token=nonce
    if args.count==4 {
        guard let parent=Int32(args[2]),parent==getppid(),UpdateLaunch.processPath(parent)==UpdateLaunch.canonical(app.appendingPathComponent("Contents/MacOS/Chenglu").path) else{throw ChengluError.message("更新请求不是来自当前客户端。")}
        try requireIdleForUpdate(app,excluding:[parent])
        try tx.writeSignal("ready",token:nonce,value:["pid":String(getpid()),"operation":args[0]])
        let deadline=CaptivePolicy.continuousSeconds()+15
        while UpdateLaunch.processPath(parent) != nil && CaptivePolicy.continuousSeconds()<deadline {Thread.sleep(forTimeInterval:0.05)}
        guard UpdateLaunch.processPath(parent)==nil else{throw ChengluError.message("客户端没有退出，更新未执行。")}
    }else if args.count != 2{throw ChengluError.message("更新参数不完整。")}
    try requireIdleForUpdate(app)
    try UpdateLaunch.requireNoProcesses(tx.directory.appendingPathComponent("previous.app"))
    try UpdateLaunch.requireNoProcesses(tx.directory.appendingPathComponent("failed.app"))
    replacementStarted=true
    if args[0]=="install" {
        _ = try tx.install()
        let process=try launch(app,token:nonce);opened=process
        let deadline=CaptivePolicy.continuousSeconds()+45
        var acknowledged=false
        while process.isRunning && CaptivePolicy.continuousSeconds()<deadline {
            if let ack=try tx.readSignal("ack",token:nonce),ack["pid"]==String(process.processIdentifier),let state=try tx.status(),ack["build"]==String(state.next.build){acknowledged=true;break}
            Thread.sleep(forTimeInterval:0.1)
        }
        guard acknowledged,process.isRunning else{throw ChengluError.message("新版未完成窗口启动确认，恢复上一版本。")}
        _ = try tx.confirm();opened=nil
        try tx.writeSignal("result",token:nonce,value:["state":"confirmed","message":"新版窗口已启动，上一版本保留，可手动回滚。"])
    }else {
        let state=args[0]=="rollback" ? try tx.rollback() : try tx.recover()
        try tx.writeSignal("result",token:nonce,value:["state":state?.phase ?? "idle","message":"更新恢复检查已完成。"])
        _ = try launch(app)
    }
}catch {
    // Only terminate the child this updater launched, never a PID discovered
    // by name or a pre-existing user process.
    if let process=opened,process.isRunning {
        process.terminate();let deadline=CaptivePolicy.continuousSeconds()+3
        while process.isRunning && CaptivePolicy.continuousSeconds()<deadline{Thread.sleep(forTimeInterval:0.05)}
        if process.isRunning{kill(process.processIdentifier,SIGKILL)};process.waitUntilExit()
    }
    var message=error.localizedDescription
    if let tx=transaction {
        if replacementStarted {do{if let state=try tx.recover(),state.phase=="rolledBack"{_ = try launch(tx.target)}}catch{message+="；自动恢复未完成："+error.localizedDescription}}
        if let token{try? tx.writeSignal("result",token:token,value:["state":"failed","message":message])}
    }
    fputs(message+"\n",stderr);exit(1)
}
