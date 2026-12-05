import Foundation
import Darwin

// A process-handshake fixture, not a GUI acceptance test. It exercises the
// production parent identity, bundle identity and startup acknowledgement.
guard CommandLine.arguments.contains("--chenglu-update-ack") else{exit(0)}
do {
    try UpdateLaunch.acknowledgeLaunch()
    let app=Bundle.main.bundleURL,tx=try UpdateTransaction(target:app,publicKey:UpdateLaunch.key(in:app))
    let deadline=CaptivePolicy.continuousSeconds()+8
    while CaptivePolicy.continuousSeconds()<deadline {
        if try tx.status()?.phase=="confirmed"{exit(0)}
        Thread.sleep(forTimeInterval:0.02)
    }
    exit(1)
}catch{exit(2)}
