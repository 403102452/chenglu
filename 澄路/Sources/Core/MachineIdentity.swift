import Foundation
import IOKit
import CryptoKit

enum MachineIdentity {
    static func installation()throws->String {
        let service=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else{throw ChengluError.message("无法读取本机硬件标识，请联系客服；不会生成临时身份绕过绑定。")}
        defer{IOObjectRelease(service)}
        guard let raw=IORegistryEntryCreateCFProperty(service,"IOPlatformUUID" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? String,UUID(uuidString:raw) != nil else{throw ChengluError.message("本机硬件标识不可用。")}
        return "mac-"+SHA256.hash(data:Data(("chenglu-machine-v1:"+raw.lowercased()).utf8)).map{String(format:"%02x",$0)}.joined()
    }
}
