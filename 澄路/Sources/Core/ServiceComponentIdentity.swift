import Foundation
import CryptoKit

struct ServiceComponentIdentity {
    let helper:String
    let engine:String
    init(helper:Data,engine:Data){self.helper=Self.digest(helper);self.engine=Self.digest(engine)}
    init(helperURL:URL,engineURL:URL)throws {self.init(helper:try Data(contentsOf:helperURL),engine:try Data(contentsOf:engineURL))}
    private static func digest(_ value:Data)->String {SHA256.hash(data:value).map{String(format:"%02x",$0)}.joined()}
    func requiresInstall(_ status:[String:Any]?)throws->Bool {
        guard let status else{return true}
        if status["serviceExecutableDigest"] as? String==helper,status["serviceEngineDigest"] as? String==engine{return false}
        guard status["phase"] as? String=="idle" else{throw ChengluError.message("正在运行的后台组件与当前应用不同，请先彻底退出防护，再重新连接以更新后台。")}
        return true
    }
}
