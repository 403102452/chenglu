import Foundation
import Darwin

guard getuid() != 0 else{fputs("Refusing root test execution\n",stderr);exit(2)}
do {
    let args=Array(CommandLine.arguments.dropFirst())
    guard args.count>=3,let key=Data(base64Encoded:try String(contentsOfFile:args[2],encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)) else{throw ChengluError.message("需要更新包与公钥。")}
    let target=args[0]=="extract" && args.count==4 ? URL(fileURLWithPath:args[3]) : nil
    let manifest=try UpdatePackage.verify(URL(fileURLWithPath:args[1]),publicKey:key,extractTo:target)
    if args[0]=="upgrade",args.count==8,let build=Int(args[4]),let floor=Int(args[6]),let os=Int(args[7]) {try manifest.requireUpgrade(bundleID:args[3],currentBuild:build,currentVersion:args[5],minimumBuild:floor,osMajor:os)}
    else if !(["verify","extract"].contains(args[0])){throw ChengluError.message("未知测试操作。")}
    print(String(decoding:try JSONEncoder().encode(manifest),as:UTF8.self))
}catch{fputs(error.localizedDescription+"\n",stderr);exit(1)}
