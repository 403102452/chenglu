import Foundation
import Darwin

var count=0
func check(_ name:String,_ value:@autoclosure ()throws->Bool)throws {guard try value() else{fatalError("FAIL: "+name)};count+=1;print("PASS "+name)}
func rejects(_ name:String,_ action:()throws->Void){do{try action();fatalError("FAIL: "+name)}catch{count+=1;print("PASS "+name)}}
let home=FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-process-"+UUID().uuidString).resolvingSymlinksInPath()
let executable=home.appendingPathComponent(".local/share/claude/versions/1.0.0")
try FileManager.default.createDirectory(at:executable.deletingLastPathComponent(),withIntermediateDirectories:true)
try FileManager.default.copyItem(at:URL(fileURLWithPath:CommandLine.arguments[1]),to:executable)
var children:[Process]=[]
defer{for child in children where child.isRunning{kill(child.processIdentifier,SIGKILL);child.waitUntilExit()};try? FileManager.default.removeItem(at:home)}
func spawn(_ arguments:[String]=[])throws->Process {
    let child=Process(),pipe=Pipe();child.executableURL=executable;child.arguments=arguments;child.standardOutput=pipe;child.standardError=FileHandle.nullDevice
    try child.run();children.append(child)
    let ready=pipe.fileHandleForReading.availableData
    guard String(decoding:ready,as:UTF8.self).contains("ready") else{fatalError("fixture not ready")};return child
}
try check("只识别固定原生安装目录",ManagedProcesses.classify(executable:executable.path,arguments:[],home:home.path)?.0=="Claude Code")
try check("普通同名程序不纳入",ManagedProcesses.classify(executable:"/tmp/claude",arguments:["claude"],home:home.path)==nil)
try check("其他用户的安装路径不纳入",ManagedProcesses.classify(executable:executable.path,arguments:[],home:"/Users/someone-else")==nil)
try check("Node命令文本不作为进程身份",ManagedProcesses.classify(executable:"/usr/bin/node",arguments:["node","-e","claude"],home:home.path)==nil)
let script=home.appendingPathComponent("node_modules/@anthropic-ai/claude-code/cli.js")
try FileManager.default.createDirectory(at:script.deletingLastPathComponent(),withIntermediateDirectories:true)
try Data("{\"name\":\"other\"}".utf8).write(to:script.deletingLastPathComponent().appendingPathComponent("package.json"))
try check("伪装包名不纳入",ManagedProcesses.classify(executable:"/usr/bin/node",arguments:["node",script.path],home:home.path)==nil)
try Data("{\"name\":\"@anthropic-ai/claude-code\"}".utf8).write(to:script.deletingLastPathComponent().appendingPathComponent("package.json"))
try check("准确Node包入口可识别",ManagedProcesses.classify(executable:"/usr/bin/node",arguments:["node",script.path],home:home.path)?.1==script.path)
let first=try spawn(),sibling=try spawn(),selected=try ManagedProcesses.inspect(first.processIdentifier,home:home.path)
try check("读取实际PID启动时间和版本身份",selected.pid==first.processIdentifier && selected.uid==getuid() && selected.startedSeconds>0 && selected.unique>0 && selected.version>0)
func changed(uid:UInt32?=nil,version:Int32?=nil,unique:UInt64?=nil,executable:String?=nil)->ManagedProcess {ManagedProcess(pid:selected.pid,uid:uid ?? selected.uid,unique:unique ?? selected.unique,version:version ?? selected.version,startedSeconds:selected.startedSeconds,startedMicroseconds:selected.startedMicroseconds,executable:executable ?? selected.executable,kind:selected.kind,script:nil)}
rejects("不同用户不可退出"){try ManagedProcesses.validate(changed(uid:getuid()+1),current:selected)}
rejects("PID复用身份变化不可退出"){try ManagedProcesses.validate(changed(unique:selected.unique+1),current:selected)}
rejects("进程exec版本变化不可退出"){try ManagedProcesses.validate(changed(version:selected.version+1),current:selected)}
rejects("路径变化不可退出"){try ManagedProcesses.validate(changed(executable:"/bin/sleep"),current:selected)}
guard let send=ManagedProcesses.signalFunction else{fatalError("audit signal unavailable")}
var wrong=audit_token_t();wrong.val=(0,getuid(),0,getuid(),0,UInt32(selected.pid),0,UInt32(bitPattern:selected.version+1))
let rejected=send(&wrong,SIGTERM)
try check("内核拒绝过期版本的真实退出信号",rejected != 0 && first.isRunning)
try ManagedProcesses.requestExit(selected,home:home.path)
let deadline=CaptivePolicy.continuousSeconds()+3
while first.isRunning && CaptivePolicy.continuousSeconds()<deadline{Thread.sleep(forTimeInterval:0.02)}
try check("只关闭选中的隔离子进程",!first.isRunning && sibling.isRunning && !ManagedProcesses.isSameRunning(selected))
rejects("重复退出已结束身份被拒绝"){try ManagedProcesses.requestExit(selected,home:home.path)}
let stubborn=try spawn(["--ignore-term"]),stubbornIdentity=try ManagedProcesses.inspect(stubborn.processIdentifier,home:home.path)
try ManagedProcesses.requestExit(stubbornIdentity,home:home.path)
Thread.sleep(forTimeInterval:0.1)
try check("不把收到退出请求当作已经退出",stubborn.isRunning && ManagedProcesses.isSameRunning(stubbornIdentity))
print("\(count) managed-process checks passed; only isolated fixture children were signalled")
