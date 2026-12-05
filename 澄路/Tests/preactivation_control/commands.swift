import Foundation
@main struct CommandTests {
 static func main()throws {
    let start=ProcessInfo.processInfo.systemUptime
    for _ in 0..<20 {guard try SystemCommand.run("/usr/bin/true",[]).code==0 else{fatalError("command")}}
    let elapsed=ProcessInfo.processInfo.systemUptime-start
    let text=try SystemCommand.run("/usr/bin/printf",["fixture-output"])
    guard text.output=="fixture-output" else{fatalError("output lost")}
    guard try SystemCommand.run("/usr/bin/false",[]).code != 0 else{fatalError("exit code lost")}
    let timeoutStart=ProcessInfo.processInfo.systemUptime
    do{_ = try SystemCommand.run("/bin/sleep",["2"],timeout:0.03);fatalError("timeout ignored")}catch{}
    guard ProcessInfo.processInfo.systemUptime-timeoutStart<1 else{fatalError("timeout did not bound command")}
    print(String(format:"20 commands: %.4f seconds; output, failure and timeout checks passed",elapsed))
 }
}
