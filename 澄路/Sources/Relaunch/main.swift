import AppKit
import Darwin

// Reopens only its own verified parent application, after that parent exits.
// It cannot stop a process, change networking, or accept an arbitrary app path.
let bundle=URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
guard getuid() != 0,CommandLine.arguments.count==2,let parent=Int32(CommandLine.arguments[1]),parent==getppid(),
      let running=NSRunningApplication(processIdentifier:parent),
      running.bundleIdentifier=="com.fengyu.chenglu",running.bundleURL?.resolvingSymlinksInPath()==bundle else{exit(1)}
let deadline=Date().addingTimeInterval(30)
while !running.isTerminated && Date()<deadline{Thread.sleep(forTimeInterval:0.1)}
guard running.isTerminated else{exit(1)}
let configuration=NSWorkspace.OpenConfiguration();configuration.activates=true
NSWorkspace.shared.openApplication(at:bundle,configuration:configuration){app,error in exit(app != nil && error==nil ? 0:1)}
RunLoop.main.run()
