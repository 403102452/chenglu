import Foundation
import CryptoKit

struct NodeReputationReceipt:Codable {
    let id:String;let deviceId:String;let reportId:String;let sourceDigest:String;let ip:String
    let verdict:String;let reason:String;let evidenceMode:String;let expiresAt:Double
    var provider:String?=nil
    var policyVersion:String?=nil
    var evidenceType:String?=nil
    var dataUpdatedAt:Double?=nil
    var dataExpiresAt:Double?=nil
    var listHits:Int?=nil
    var asn:Int?=nil
    var timezone:String?=nil
    var country:String?=nil
    var eligibleForConnection:Bool{verdict=="passed" && evidenceMode=="live"}
    static func verify(_ envelope:SignedEnvelope,keyPEM:String,deviceID:String,report:NodeScreeningReport,ip:String,now:Date=Date())throws->Self {
        let b64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:b64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let data=Data(base64Encoded:envelope.payload),data.count<=16384,let sig=Data(base64Encoded:envelope.signature) else{throw ChengluError.message("信誉回执格式无效。")}
        let key=try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
        guard key.isValidSignature(sig,for:data),let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any],raw["schema"] as? Int==1,raw["topic"] as? String=="claude-screening",let issued=raw["issuedAt"] as? Double,issued<=now.timeIntervalSince1970*1000+5000 else{throw ChengluError.message("信誉回执未通过签名或时间校验。")}
        let result=try JSONDecoder().decode(Self.self,from:data)
        guard UUID(uuidString:result.deviceId) != nil,UUID(uuidString:result.deviceId)==UUID(uuidString:deviceID),UUID(uuidString:result.reportId)==report.id,result.sourceDigest==report.sourceDigest,result.ip==ip,["passed","excluded","unknown"].contains(result.verdict),result.expiresAt>now.timeIntervalSince1970*1000,result.expiresAt>issued,result.expiresAt-issued<=ReputationRenewalPolicy.lifetime*1000 else{throw ChengluError.message("信誉回执已过期或与当前订阅、设备不符。")}
        if result.evidenceType == "public-feed-screening",result.verdict != "unknown" {
            guard result.policyVersion == "public-feeds-v1",let updated=result.dataUpdatedAt,let expiry=result.dataExpiresAt,updated.isFinite,expiry.isFinite,updated<=issued,expiry>=result.expiresAt,let hits=result.listHits,hits>=0,
                  (result.verdict != "passed" || (hits==0 && (result.asn ?? 0)>0)),
                  (result.verdict != "excluded" || hits>=3) else{throw ChengluError.message("免费检测的数据来源或有效期不完整，请复检。")}
        }
        return result
    }
}
