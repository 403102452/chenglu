import Foundation
import Darwin

// This harness never runs as root. It cannot change the machine clock.
guard getuid() != 0 else{fputs("Refusing root execution\n",stderr);exit(2)}
do {
    if CommandLine.arguments.count==2,CommandLine.arguments[1]=="--permission-test" {
        let reference=ClockReference(measuredAt:Date(),referenceAt:Date(),continuousAt:CaptivePolicy.continuousSeconds(),uncertainty:1,sources:ClockPolicy.sources)
        do{_ = try GuardClock().apply(reference);exit(3)}catch{print("PASS ordinary user cannot calibrate system clock")}
    }else if CommandLine.arguments.count==2,let port=Int(CommandLine.arguments[1]) {
        let value=try GuardClock().measure(port:port,generation:UUID().uuidString)
        print(String(decoding:try JSONEncoder().encode(value),as:UTF8.self))
    }else{exit(2)}
}catch{fputs(error.localizedDescription+"\n",stderr);exit(1)}
