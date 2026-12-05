import Foundation
import CryptoKit

struct SignedEnvelope:Codable {let payload:String;let signature:String;let keyId:String}
struct ManagedExit:Codable {let id:String;let name:String;let expectedIPv4:String?;let testOnly:Bool;var source:String?=nil}
struct ManagedConfig {
    let deviceID:String;let revision:Int;let expiresAt:Date;let exits:[ManagedExit];let providers:[String:Data];let licenseID:String?;var mode:String="local-sandbox"
    func trustedManagedExit(_ id:String)->Bool {mode=="website-managed" && exits.contains{$0.id==id && $0.source=="managed" && !$0.testOnly && $0.expectedIPv4.map(IPv4.isPublicAddress)==true}}
    static func verify(_ envelope:SignedEnvelope,publicKeyPEM:String,deviceID:String,minimumRevision:Int,now:Date=Date())throws->ManagedConfig {
        let base64=publicKeyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard let der=Data(base64Encoded:base64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),let payload=Data(base64Encoded:envelope.payload),payload.count<=4*1024*1024,let signature=Data(base64Encoded:envelope.signature) else{throw ChengluError.message("签名配置封装无效。")}
        let key=try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32))
        guard key.isValidSignature(signature,for:payload) else{throw ChengluError.message("配置签名验证失败，未导入线路。")}
        guard let object=try JSONSerialization.jsonObject(with:payload) as? [String:Any],object["schema"] as? Int==1,["local-sandbox","website-managed"].contains(object["mode"] as? String ?? ""),object["deviceId"] as? String==deviceID,let revision=object["revision"] as? Int,revision>=minimumRevision,let expires=object["expiresAt"] as? Double,let issued=object["issuedAt"] as? Double,issued/1000<=now.timeIntervalSince1970+60,expires>issued,expires/1000>now.timeIntervalSince1970,expires-issued<=900_000,let raw=object["exits"] as? [[String:Any]],raw.count<=5 else{throw ChengluError.message("配置设备、版本或有效期不匹配，未导入线路。")}
        var exits=[ManagedExit](),providers=[String:Data]()
        for item in raw {
            let exit=try JSONDecoder().decode(ManagedExit.self,from:JSONSerialization.data(withJSONObject:item))
            guard !exit.id.isEmpty,exit.id.count<=100,providers[exit.id]==nil,!exit.name.isEmpty,exit.name.count<=100,let provider=item["provider"] as? [String:Any] else{throw ChengluError.message("签名配置的出口无效。")}
            if let ip=exit.expectedIPv4,!ip.isEmpty,!IPv4.isAddress(ip){throw ChengluError.message("签名配置的预期出口不是IPv4。")}
            let nodes=try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:provider))
            providers[exit.id]=try JSONSerialization.data(withJSONObject:["proxies":nodes],options:.withoutEscapingSlashes);exits.append(exit)
        }
        let licenseID=object["licenseId"] as? String
        if let licenseID,UUID(uuidString:licenseID)==nil{throw ChengluError.message("签名配置的授权标识无效。")}
        return ManagedConfig(deviceID:deviceID,revision:revision,expiresAt:Date(timeIntervalSince1970:expires/1000),exits:exits,providers:providers,licenseID:licenseID,mode:object["mode"] as! String)
    }
}
