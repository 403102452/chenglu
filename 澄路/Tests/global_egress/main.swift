import Foundation

// Emit the production routing policy for a loopback-only engine test.
// Test harness explicitly disables privileged TUN/DNS listeners; it never
// installs PF or changes system proxy settings.
let args=CommandLine.arguments
guard args.count==5,let proxyPort=Int(args[1]),let mixedPort=Int(args[2]),let controllerPort=Int(args[3]) else{fatalError("fixture arguments")}
var options=GuardOptions();options.allowLAN=false;options.mixedPort=mixedPort;options.controllerPort=controllerPort
let node:[String:Any]=["name":"fixed-fixture","type":"socks5","server":"127.0.0.1","port":proxyPort]
let data=try GuardConfig.make(nodes:[node],endpoints:[GuardEndpoint(address:"127.0.0.1",port:proxyPort,transport:"tcp")],options:options,secret:String(repeating:"fixture",count:8),interface:"lo0")
try data.write(to:URL(fileURLWithPath:args[4]))
