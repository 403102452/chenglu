import Foundation
import Darwin

guard getuid() != 0 else{fputs("Refusing root fixture execution\n",stderr);exit(2)}
do {
    let args=Array(CommandLine.arguments.dropFirst()),env=ProcessInfo.processInfo.environment
    guard args.count==2 else{throw ChengluError.message("operation fixture-directory")}
    func canonical(_ path:String)throws->URL {guard let pointer=realpath(path,nil) else{throw ChengluError.message("Fixture path missing")};defer{free(pointer)};return URL(fileURLWithPath:String(cString:pointer))}
    let base=try canonical(args[1]),temp=try canonical(FileManager.default.temporaryDirectory.path)
    guard base.path.hasPrefix(temp.path+"/chenglu-service-install-"),base.path != temp.path else{throw ChengluError.message("Only an isolated temporary fixture is allowed")}
    let fm=FileManager.default,version=env["CHENGLU_TEST_VERSION"] ?? "0.2.0"
    let layout=ServiceInstallLayout(root:base.appendingPathComponent("System"),launchPlist:base.appendingPathComponent("LaunchDaemons/service.plist"),version:version)
    for folder in [layout.root,layout.root.appendingPathComponent("versions"),layout.installed,layout.launchPlist.deletingLastPathComponent()] {
        if !fm.fileExists(atPath:folder.path){try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
    }
    let state=base.appendingPathComponent("simulation.json")
    func load()throws->[String:Int] {if !fm.fileExists(atPath:state.path){return ["running":0,"starts":0,"stops":0]};return try JSONDecoder().decode([String:Int].self,from:Data(contentsOf:state))}
    func save(_ value:[String:Int])throws {try JSONEncoder().encode(value).write(to:state,options:.atomic)}
    func write(_ value:String,_ url:URL,mode:Int=0o600)throws {try Data(value.utf8).write(to:url);try fm.setAttributes([.posixPermissions:mode],ofItemAtPath:url.path)}
    if args[0]=="seed" {
        try write("old-helper",layout.targets["helper"]!,mode:0o755);try write("old-engine",layout.targets["engine"]!,mode:0o755)
        try write("old-launch",layout.launchPlist,mode:0o644);try write("0.1.0",layout.targets["version"]!);try write("original-idle-journal",layout.targets["state"]!)
        try write("unrelated-runtime-preserved",layout.root.appendingPathComponent("unrelated"));try save(["running":1,"starts":0,"stops":0]);print("seeded");exit(0)
    }
    let effects=ServiceInstallEffects(registered:{try load()["running"]==1},stop:{
        if env["CHENGLU_TEST_FAIL"]=="stop"{throw ChengluError.message("simulated stop failure")}
        var value=try load();value["running"]=0;value["stops",default:0]+=1;try save(value)
    },start:{
        let registration=try String(contentsOf:layout.launchPlist,encoding:.utf8)
        if env["CHENGLU_TEST_FAIL"]=="start",registration=="new-launch"{throw ChengluError.message("simulated new bootstrap failure")}
        if env["CHENGLU_TEST_FAIL"]=="rollback-start",registration=="old-launch"{throw ChengluError.message("simulated old bootstrap failure")}
        var value=try load();value["running"]=1;value["starts",default:0]+=1;try save(value)
    },healthy:{expected in
        if expected != nil,env["CHENGLU_TEST_FAIL"]=="health" || env["CHENGLU_TEST_FAIL"]=="rollback-start"{return false}
        return try load()["running"]==1
    })
    let transaction=try ServiceInstallTransaction(layout:layout,effects:effects,checkpoint:{step in
        if env["CHENGLU_TEST_CRASH"]==step{_exit(77)}
        if env["CHENGLU_TEST_THROW"]==step{throw ChengluError.message("simulated failure at "+step)}
    })
    if args[0]=="install" {try transaction.install(helper:Data("new-helper".utf8),engine:Data("new-engine".utf8),launchPlist:Data("new-launch".utf8),validate:{if env["CHENGLU_TEST_FAIL"]=="preflight"{throw ChengluError.message("simulated cancelled preflight")}})}
    else if args[0]=="recover" {try transaction.recover()}
    else if args[0]=="hold-lock" {try transaction.withReadyState{try write("held",base.appendingPathComponent("lock-held"));Thread.sleep(forTimeInterval:10)}}
    else{throw ChengluError.message("Unknown fixture operation")}
    print("completed "+args[0])
}catch{fputs(error.localizedDescription+"\n",stderr);exit(1)}
