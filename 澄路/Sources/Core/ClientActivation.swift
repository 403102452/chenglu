import Foundation
import CryptoKit

enum ClientActivationPolicy {
    static func validCode(_ code:String,website:Bool)->Bool {
        code.range(of:website ? #"^CL-[A-F0-9]{48}$"# : #"^TEST-[A-F0-9]{40}$"#,options:.regularExpression) != nil
    }
    static func verify(_ data:Data,keyPEM:String,code:String,installation:String,requestKey:String,now:Date=Date())throws->WebsiteActivationCredentials {
        guard data.count<=16384 else{throw ChengluError.message("激活回执过大，未保存授权。")}
        let value=try JSONDecoder().decode(WebsiteActivationCredentials.self,from:data)
        let key64=keyPEM.components(separatedBy:.newlines).filter{!$0.hasPrefix("-----")}.joined()
        guard data.count<=16384,let der=Data(base64Encoded:key64),der.count==44,der.prefix(12)==Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]),
              let payload=Data(base64Encoded:value.receipt.payload),payload.count<=8192,
              let signature=Data(base64Encoded:value.receipt.signature),
              try Curve25519.Signing.PublicKey(rawRepresentation:der.suffix(32)).isValidSignature(signature,for:payload),
              let r=try JSONSerialization.jsonObject(with:payload) as? [String:Any],
              r["schema"] as? Int==1,r["mode"] as? String=="local-sandbox",r["topic"] as? String=="client-code-activation",
              r["deviceId"] as? String==value.deviceId,UUID(uuidString:value.deviceId) != nil,
              value.deviceToken.range(of:#"^[A-Za-z0-9_-]{32,200}$"#,options:.regularExpression) != nil,
              r["tokenHash"] as? String==WebsiteActivationIntent.digest(value.deviceToken),
              r["codeHash"] as? String==WebsiteActivationIntent.digest(code),r["installation"] as? String==installation,
              r["requestKey"] as? String==requestKey,let license=r["licenseId"] as? String,UUID(uuidString:license) != nil,
              let issued=r["issuedAt"] as? Double,let expiry=r["expiresAt"] as? Double,
              issued.isFinite,expiry.isFinite,issued<=now.timeIntervalSince1970*1000+5000,
              expiry>now.timeIntervalSince1970*1000,expiry>issued,expiry-issued<=60000
        else{throw ChengluError.message("激活回执签名或有效期不正确，未保存授权。")}
        return value
    }
}

/// A fresh, signed entitlement permits fixed self-subscription use independently
/// of optional target-site/reputation screening. No boolean admission override.
struct SubscriptionPermit:Codable {
    let envelope:SignedEnvelope
    let keyPEM:String
    let deviceID:String
    let nonce:String
    func verified(now:Date=Date())throws->PreparationBusiness {
        try PreparationBusiness.verify(envelope,keyPEM:keyPEM,deviceID:deviceID,nonce:nonce,now:now)
    }
}

enum FixedProxyConfig {
    static func make(nodes:[[String:Any]],selected:String?,port:Int,controller:Int,secret:String)throws->Data {
        guard (1024...65535).contains(port),(1024...65535).contains(controller),port != controller,secret.count>=24 else{throw ChengluError.message("本地代理端口或控制凭据无效。")}
        var clean=try NodePolicy.sanitize(JSONSerialization.data(withJSONObject:["proxies":nodes]))
        for index in clean.indices{clean[index]["name"]="节点 / "+(clean[index]["name"] as! String)}
        let names=clean.compactMap{$0["name"] as? String}
        let fixed=try LinePolicy.selection(selected,names:names)
        guard fixed != ConfigFactory.automatic else{throw ChengluError.message("保留其他代理的本地模式只允许固定线路，请手动选择一条线路。")}
        return try JSONSerialization.data(withJSONObject:[
            "mixed-port":port,"bind-address":"127.0.0.1","allow-lan":false,
            "external-controller":"127.0.0.1:\(controller)","secret":secret,
            "mode":"rule","log-level":"silent","ipv6":false,"tun":["enable":false],"dns":["enable":false],
            "profile":["store-selected":false],"proxies":clean,
            "proxy-groups":[["name":ConfigFactory.choice,"type":"select","proxies":[fixed]+names.filter{$0 != fixed},"empty-fallback":"REJECT"]],
            "rules":["MATCH,"+ConfigFactory.choice]
        ],options:[.sortedKeys,.withoutEscapingSlashes])
    }
}
