import Foundation
import Darwin

guard getuid() != 0 else{fputs("Refusing root test execution\n",stderr);exit(2)}
do {
    let args=Array(CommandLine.arguments.dropFirst())
    guard args.count>=3,let key=Data(base64Encoded:try String(contentsOfFile:args[2],encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)) else{throw ChengluError.message("operation target public-key [package] [crash-step]")}
    let crash=ProcessInfo.processInfo.environment["CHENGLU_TEST_CRASH_STEP"]
    let transaction=try UpdateTransaction(target:URL(fileURLWithPath:args[1]),publicKey:key,afterStep:{step in if step==crash{_exit(77)}})
    let value:UpdateReceipt?
    switch args[0] {
    case "prepare":guard args.count==4 else{throw ChengluError.message("Missing package")};value=try transaction.prepare(package:URL(fileURLWithPath:args[3]))
    case "install":value=try transaction.install()
    case "confirm":value=try transaction.confirm()
    case "rollback":value=try transaction.rollback()
    case "recover":value=try transaction.recover()
    case "discard":value=try transaction.discard()
    case "floor":print(try transaction.minimumBuild());exit(0)
    case "status":value=try transaction.status()
    default:throw ChengluError.message("Unknown operation")
    }
    if let value{print(String(decoding:try JSONEncoder().encode(value),as:UTF8.self))}else{print("null")}
}catch{fputs(error.localizedDescription+"\n",stderr);exit(1)}
