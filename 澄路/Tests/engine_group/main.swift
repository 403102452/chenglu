import Foundation
var count=0
let path="/Library/Application Support/Chenglu/System/versions/0.3.3/mihomo"
func validate(_ rows:String,_ expected:Int32?=123,_ active:Bool=true,_ actual:String?=path,_ alive:Bool=true)throws {
 try EngineGroupPolicy.validate(rows,group:59991,ownActive:active,expectedPID:expected,enginePath:path,executable:{_ in actual},exists:{_ in alive})
}
func pass(_ name:String,_ action:()throws->Void)throws{try action();count+=1;print("PASS "+name)}
func reject(_ name:String,_ action:()throws->Void){do{try action();fatalError(name)}catch{count+=1;print("PASS "+name)}}
try pass("own root engine uses OS path, independent of ps display"){try validate(" 123 0 59991\n")}
try pass("unrelated user groups remain unaffected"){try validate("456 501 20\n123 0 59991")}
reject("same executable in foreign PID rejected"){try validate("456 0 59991")}
reject("expected PID reused by another executable rejected"){try validate("123 0 59991",123,true,"/tmp/mihomo")}
reject("matching PID cannot authorize missing live path"){try validate("123 0 59991",123,true,nil)}
reject("nonroot engine rejected"){try validate("123 501 59991")}
reject("no existing ownership cannot exempt a process"){try validate("123 0 59991",123,false)}
reject("missing recorded PID cannot exempt a process"){try validate("123 0 59991",nil)}
reject("another member in the same group rejected"){try validate("123 0 59991\n124 0 59991")}
try pass("exited process snapshot does not block recovery"){try validate("456 0 59991",123,true,nil,false)}
reject("malformed identity fails closed"){try validate("123 0")}
precondition(NativeProcessIdentity.executablePath(getpid()) != nil);count+=1
print("\(count) engine identity checks passed")

// A real macOS zombie reproduces the screenshot's exact identity pattern:
// kill(pid, 0) succeeds, but proc_pidpath reports ESRCH.
var zombie:Int32=0
let arg=strdup("/usr/bin/true")!;defer{free(arg)}
var args:[UnsafeMutablePointer<CChar>?]=[arg,nil]
precondition(posix_spawn(&zombie,"/usr/bin/true",nil,nil,&args,nil)==0)
var waited:Int32=0;defer{waitpid(zombie,&waited,0)}
for _ in 0..<100 {if !NativeProcessIdentity.canRun(zombie){break};usleep(10_000)}
precondition(kill(zombie,0)==0 && NativeProcessIdentity.executablePath(zombie)==nil)
precondition(!NativeProcessIdentity.canRun(zombie));count+=1
try pass("real exited zombie cannot block isolation group preflight") {
    try EngineGroupPolicy.validate("\(zombie) \(getuid()) \(getgid())",group:getgid(),ownActive:false,expectedPID:nil,enginePath:path,executable:NativeProcessIdentity.executablePath,exists:NativeProcessIdentity.canRun)
}
precondition(NativeProcessIdentity.canRun(getpid()));count+=1
reject("live unidentified process remains blocked") {
    try EngineGroupPolicy.validate("\(getpid()) \(getuid()) \(getgid())",group:getgid(),ownActive:false,expectedPID:nil,enginePath:path,executable:{_ in nil},exists:NativeProcessIdentity.canRun)
}
print("\(count) total engine identity checks passed")
